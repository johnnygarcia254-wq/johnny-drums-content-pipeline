import XCTest
import AVFoundation
@testable import DrumReelsCore

/// End-to-end checks on a synthetic take. Run with `swift test` on a Mac, or the DrumReelsCore
/// scheme in an iOS simulator. These do not substitute for the real iRig acceptance test.
final class PipelineTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("DrumReelsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    // Test folders are left in the system temp directory, which the OS clears.

    /// Settings that change the sound clearly but keep the dry hit dominant.
    static var audibleSettings: KitStripSettings {
        var s = KitStripSettings()
        s.levelDB = -3
        s.eqBands[0].gainDB = 4
        s.eqBands[1].gainDB = -3
        s.eqBands[2].gainDB = 3
        s.compressor.thresholdDB = -24
        s.reverb.wetPercent = 20
        return s
    }

    func importFixture() async throws -> (SyntheticMovieFactory.Fixture, ProjectStore, ImportedProject) {
        let fixture = try await SyntheticMovieFactory.make(in: tmp.appendingPathComponent("fixture"))
        let store = ProjectStore(root: tmp.appendingPathComponent("store"))
        let project = try store.importOriginal(from: fixture.url)
        return (fixture, store, project)
    }

    func readChannel0(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    func firstOnset(_ x: [Float], after start: Int = 0, threshold: Float = 0.05) -> Int? {
        (start..<x.count).first { abs(x[$0]) > threshold }
    }

    // MARK: Source preservation

    func testImportCopiesExactBytesAndPipelineNeverChangesOriginal() async throws {
        let (fixture, store, project) = try await importFixture()
        let fixtureHash = try ProjectStore.sha256(of: fixture.url)
        XCTAssertEqual(project.record.sha256, fixtureHash)

        let extracted = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
        let render = try OfflineRenderer.render(extracted, settings: Self.audibleSettings, to: project.renderURL(slot: 0))
        _ = try await VideoExporter.export(sourceURL: project.originalURL, processedAudioURL: render.fileURL,
                                           audioStart: extracted.startTime, to: project.nextExportURL())

        XCTAssertTrue(try store.verifyOriginal(project))
        XCTAssertEqual(try ProjectStore.sha256(of: fixture.url), fixtureHash, "caller's file must be untouched")
        let perms = try FileManager.default.attributesOfItem(atPath: project.originalURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue, 0o444)
    }

    // MARK: Extraction timing

    func testExtractionKeepsLengthAndHitPositions() async throws {
        let (fixture, _, project) = try await importFixture()
        let extracted = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
        XCTAssertEqual(extracted.sampleRate, fixture.sampleRate)
        XCTAssertEqual(extracted.sourceChannelCount, 1)
        XCTAssertEqual(extracted.timestampDiscontinuities, 0)
        XCTAssertEqual(extracted.startTime.seconds, 0, accuracy: 0.001)
        XCTAssertEqual(extracted.durationSeconds, fixture.duration, accuracy: 0.05)

        let x = try readChannel0(extracted.fileURL)
        var search = 0
        for t in fixture.hitTimes {
            let onset = try XCTUnwrap(firstOnset(x, after: search), "hit at \(t)s not found")
            XCTAssertEqual(Double(onset) / fixture.sampleRate, t, accuracy: 0.001, "hit at \(t)s moved")
            search = onset + Int(0.1 * fixture.sampleRate)
        }
    }

    // MARK: Rendering and latency

    func testBypassedRenderIsIdenticalToExtractedAudio() async throws {
        let (_, _, project) = try await importFixture()
        let extracted = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
        var s = Self.audibleSettings
        s.processingBypassed = true
        let render = try OfflineRenderer.render(extracted, settings: s, to: project.renderURL(slot: 0))
        XCTAssertEqual(render.effectsUsed, [])
        XCTAssertEqual(render.compensatedLatencyFrames, 0)
        let a = try readChannel0(extracted.fileURL), b = try readChannel0(render.fileURL)
        XCTAssertEqual(a.count, b.count)
        let maxDiff = zip(a, b).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(maxDiff, 1e-6)
    }

    func testProcessedRenderIsLatencyCompensatedAndSameLength() async throws {
        let (_, _, project) = try await importFixture()
        let extracted = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
        let render = try OfflineRenderer.render(extracted, settings: Self.audibleSettings, to: project.renderURL(slot: 1))
        XCTAssertEqual(render.effectsUsed, ["EQ", "Compressor", "Reverb"])
        XCTAssertEqual(render.frameCount, extracted.frameCount)
        print("Measured chain latency: \(render.compensatedLatencyFrames) frames; reported: \(render.reportedLatencySeconds * extracted.sampleRate) frames")

        let a = try readChannel0(extracted.fileURL), b = try readChannel0(render.fileURL)
        XCTAssertNotEqual(a, b, "processing should change the audio")
        let est = SyncAnalyzer.estimateOffset(reference: a, candidate: b, maxLag: 960)
        XCTAssertEqual(est.lagSamples, 0, accuracy: 2, "processed audio shifted by \(est.lagSamples) samples")
        XCTAssertFalse(est.hitLimit)
    }

    // MARK: Export

    func testExportHasOneReplacementAudioTrackAndPassthroughVideo() async throws {
        let (_, _, project) = try await importFixture()
        let extracted = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
        let render = try OfflineRenderer.render(extracted, settings: Self.audibleSettings, to: project.renderURL(slot: 0))
        let result = try await VideoExporter.export(sourceURL: project.originalURL, processedAudioURL: render.fileURL,
                                                    audioStart: extracted.startTime, to: project.nextExportURL())
        let out = AVURLAsset(url: result.fileURL)
        let audio = try await out.loadTracks(withMediaType: .audio)
        let video = try await out.loadTracks(withMediaType: .video)
        XCTAssertEqual(audio.count, 1, "export must contain only the replacement mix")
        XCTAssertEqual(video.count, 1)
        let desc = try await audio[0].load(.formatDescriptions).first!
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)!.pointee
        XCTAssertEqual(asbd.mFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(asbd.mChannelsPerFrame, 2)

        let srcAsset = AVURLAsset(url: project.originalURL)
        let srcVideo = try await srcAsset.loadTracks(withMediaType: .video)[0]
        let srcCount = try await sampleCount(srcVideo, in: srcAsset)
        let outCount = try await sampleCount(video[0], in: out)
        XCTAssertEqual(srcCount, outCount, "passthrough must keep every video frame")
    }

    func testBypassExportIsInSyncAtStartAndEnd() async throws {
        try await assertExportSync(settings: { var s = KitStripSettings(); s.processingBypassed = true; return s }(),
                                   minCorrelation: 0.9)
    }

    func testProcessedExportIsInSyncAtStartAndEnd() async throws {
        try await assertExportSync(settings: Self.audibleSettings, minCorrelation: 0.5)
    }

    func assertExportSync(settings: KitStripSettings, minCorrelation: Double) async throws {
        let (_, _, project) = try await importFixture()
        let extracted = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
        let render = try OfflineRenderer.render(extracted, settings: settings, to: project.renderURL(slot: 0))
        let result = try await VideoExporter.export(sourceURL: project.originalURL, processedAudioURL: render.fileURL,
                                                    audioStart: extracted.startTime, to: project.nextExportURL())
        let report = try await SyncAnalyzer.measure(originalURL: project.originalURL, exportedURL: result.fileURL,
                                                    windowSeconds: 2)
        print("Sync report: start \(report.start.offsetMilliseconds) ms (r=\(report.start.correlation)), end \(report.end.offsetMilliseconds) ms (r=\(report.end.correlation)), drift \(report.driftMilliseconds) ms")
        // 0.5 ms is a regression bound for this synthetic fixture only, not an agreed product tolerance.
        XCTAssertEqual(report.start.offsetMilliseconds, 0, accuracy: 0.5)
        XCTAssertEqual(report.end.offsetMilliseconds, 0, accuracy: 0.5)
        XCTAssertEqual(report.driftMilliseconds, 0, accuracy: 0.5)
        XCTAssertGreaterThan(report.start.correlation, minCorrelation)
        XCTAssertGreaterThan(report.end.correlation, minCorrelation)
        XCTAssertEqual(report.videoStartDeltaMilliseconds, 0, accuracy: 0.01)
        XCTAssertEqual(report.videoDurationDeltaMilliseconds, 0, accuracy: 0.01)
    }

    // MARK: Preview

    func testPreviewCompositionMutesExactlyOneAudioSource() async throws {
        let (_, _, project) = try await importFixture()
        let extracted = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
        let render = try OfflineRenderer.render(extracted, settings: Self.audibleSettings, to: project.renderURL(slot: 0))
        let preview = try await PreviewBuilder.build(sourceURL: project.originalURL, processedAudioURL: render.fileURL,
                                                     audioStart: extracted.startTime)
        for mode in ListenMode.allCases {
            let mix = preview.audioMix(for: mode)
            var audible = 0
            for p in mix.inputParameters {
                var startVolume: Float = -1, endVolume: Float = -1
                var range = CMTimeRange()
                XCTAssertTrue(p.getVolumeRamp(for: .zero, startVolume: &startVolume, endVolume: &endVolume, timeRange: &range))
                if startVolume > 0 { audible += 1 }
                let expected: Float = p.trackID == preview.processedAudioTrackID
                    ? mode.trackVolumes.processed : mode.trackVolumes.original
                XCTAssertEqual(startVolume, expected)
            }
            XCTAssertEqual(mix.inputParameters.count, 2)
            XCTAssertEqual(audible, 1, "\(mode) must have exactly one audible source")
        }
    }

    /// `asset` is passed in (not read from `track.asset`, which is weak) so it stays alive while reading.
    private func sampleCount(_ track: AVAssetTrack, in asset: AVAsset) async throws -> Int {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(out)
        reader.startReading()
        var n = 0
        while let sb = out.copyNextSampleBuffer() { n += CMSampleBufferGetNumSamples(sb) }
        return n
    }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: sampleCount now takes the asset explicitly
// (the weak track.asset was nil in cloud run #1 and crashed the test process).
