import SwiftUI
import AVFoundation
import Observation
import DrumReelsCore

/// App state for milestone 1A: import -> extract -> process -> preview -> export -> measure sync.
@MainActor
@Observable
final class ProjectModel {
    enum Phase: Equatable {
        case empty
        case importing
        case processing
        case ready
        case exporting(Double)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .importing, .processing, .exporting: return true
            default: return false
            }
        }
    }

    private(set) var phase: Phase = .empty
    private(set) var project: ImportedProject?
    private(set) var extracted: ExtractedAudio?
    private(set) var render: RenderResult?
    private(set) var lastExportURL: URL?
    private(set) var syncReport: SyncReport?
    private(set) var isMeasuringSync = false
    private(set) var originalVerified: Bool?

    var settings = KitStripSettings() {
        didSet { if settings != oldValue { scheduleRender() } }
    }
    /// Kick/snare triggers (milestone 1B). Changing them re-picks hits (fast) and re-renders.
    var triggers = TriggerSettings() {
        didSet {
            guard triggers != oldValue else { return }
            for instrument in [DrumInstrument.kick, .snare]
            where triggers.detectionBand(for: instrument) != oldValue.detectionBand(for: instrument) {
                restem(instrument)
            }
            updateHits()
            scheduleRender()
        }
    }
    private(set) var hits: [DetectedHit] = []
    @ObservationIgnored private var hitAnalysis: HitAnalysis? {
        didSet { waveCache = [:] }
    }
    @ObservationIgnored private var waveCache: [WaveSource: (levels: [Float], peak: Float)] = [:]
    /// The owner's fixes to this take's hits (Hits tool). Cleared when a new take is imported.
    var edits = HitEdits() {
        didSet { if edits != oldValue { updateHits(); scheduleRender() } }
    }

    /// Per-hop level of a waveform source and its peak, for the Hits timeline (cached).
    func waveform(_ source: WaveSource) -> (levels: [Float], peak: Float, hopSeconds: Double) {
        guard let analysis = hitAnalysis else { return ([], 1, 0.001) }
        if let cached = waveCache[source] { return (cached.levels, cached.peak, analysis.hopSeconds) }
        let levels = analysis.envelope(source)
        let peak = max(levels.max() ?? 1, 1e-6)
        waveCache[source] = (levels, peak)
        return (levels, peak, analysis.hopSeconds)
    }

    /// Playhead position in audio-file seconds (the hits' timeline).
    var audioSeconds: Double {
        let t = player.currentTime().seconds - (extracted?.startTime.seconds ?? 0)
        return t.isFinite ? t : 0
    }

    func seek(toAudioSeconds seconds: Double) {
        let start = extracted?.startTime.seconds ?? 0
        let t = max(0, seconds + (start.isFinite ? start : 0))
        player.seek(to: CMTime(seconds: t, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func removeHit(_ hit: DetectedHit) { var e = edits; e.remove(hit); edits = e }

    func relabelHit(_ hit: DetectedHit, to instrument: DrumInstrument) { var e = edits; e.relabel(hit, to: instrument); edits = e }

    /// Adds a hit at the playhead, snapped to the nearest sound onset within 50 ms when there is one.
    func addHit(_ instrument: DrumInstrument) {
        guard let audio = extracted else { return }
        var frame = Int64(audioSeconds * audio.sampleRate)
        if let onset = hitAnalysis?.onsetNear(frame: frame, within: Int64(0.05 * audio.sampleRate)) { frame = onset }
        var e = edits
        e.add(instrument, frame: frame)
        edits = e
    }

    /// Moves a dot to a point on the displayed picture (0...1 each way).
    func moveDot(_ instrument: DrumInstrument, x: Float, y: Float) {
        guard var zone = dots.zone(for: instrument) else { return }
        zone.x = min(max(x, 0), 1)
        zone.y = min(max(y, 0), 1)
        dots.setZone(zone)
    }
    @ObservationIgnored private var restemTasks: [DrumInstrument: Task<Void, Never>] = [:]
    /// True while a retuned kick or snare detection stem is being rebuilt.
    private(set) var isRetuning = false

    /// Rebuilds one hidden detection stem after its filter changed (debounced; the stem is never heard).
    private func restem(_ instrument: DrumInstrument) {
        restemTasks[instrument]?.cancel()
        guard let audio = extracted else { return }
        let url = audio.fileURL
        let band = triggers.detectionBand(for: instrument)
        isRetuning = true
        restemTasks[instrument] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let levels = try? await Task.detached(priority: .userInitiated) {
                try HitAnalysis.stemLevels(fileURL: url, band: band)
            }.value
            guard !Task.isCancelled, let self else { return }
            if let levels, let analysis = self.hitAnalysis {
                self.hitAnalysis = analysis.replacingStem(instrument, band: band, levels: levels)
                self.updateHits()
                self.scheduleRender()
            }
            self.restemTasks[instrument] = nil
            self.isRetuning = !self.restemTasks.isEmpty
        }
    }

    /// How far the kick or snare hits stand out in their detection stem, in dB (nil if no hits).
    func separationDB(_ instrument: DrumInstrument) -> Float? {
        hitAnalysis?.separationDB(for: instrument, sensitivity: triggers[instrument].sensitivity)
    }
    /// Taught drum sounds (1C). Saved on the phone and reused for every take.
    private(set) var calibration = ProjectModel.loadCalibration() {
        didSet {
            if calibration != oldValue {
                ProjectModel.saveCalibration(calibration)
                updateHits()
                scheduleRender()
            }
        }
    }

    /// Visual trigger dots (hybrid). Saved on the phone; reused for takes filmed from the same spot.
    var dots = ProjectModel.loadDots() {
        didSet {
            if dots != oldValue {
                if let data = try? JSONEncoder().encode(dots) { UserDefaults.standard.set(data, forKey: ProjectModel.dotsKey) }
                updateHits()
                scheduleRender()
            }
        }
    }
    /// The drum whose dot the next tap on the video places (nil when not placing).
    var placingDot: DrumInstrument?
    /// Displayed width / height of the video, once read.
    private(set) var videoAspect: Double?
    private(set) var isReadingVideo = false
    @ObservationIgnored private var motionGrid: MotionGrid?

    private static let dotsKey = "visualDots.v1"

    private static func loadDots() -> DotSettings {
        guard let data = UserDefaults.standard.data(forKey: dotsKey),
              let value = try? JSONDecoder().decode(DotSettings.self, from: data) else { return DotSettings() }
        return value
    }

    /// Places (or moves) the dot being placed at a point on the displayed picture (0...1 each way).
    func placeDot(x: Float, y: Float) {
        guard let instrument = placingDot else { return }
        var zone = dots.zone(for: instrument) ?? VisualZone(instrument: instrument, x: x, y: y)
        zone.x = min(max(x, 0), 1)
        zone.y = min(max(y, 0), 1)
        zone.enabled = true
        dots.setZone(zone)
        placingDot = nil
    }

    /// True if a hit of `instrument` lies within 80 ms of `audioSeconds` (for flashing its dot).
    func hasHit(_ instrument: DrumInstrument, nearAudioSeconds audioSeconds: Double) -> Bool {
        guard let audio = extracted, !hits.isEmpty else { return false }
        let center = Int64(audioSeconds * audio.sampleRate), span = Int64(0.08 * audio.sampleRate)
        var lo = 0, hi = hits.count
        while lo < hi { let mid = (lo + hi) / 2; if hits[mid].frame < center - span { lo = mid + 1 } else { hi = mid } }
        var i = lo
        while i < hits.count, hits[i].frame <= center + span {
            if hits[i].instrument == instrument { return true }
            i += 1
        }
        return false
    }

    private static let calibrationKey = "triggerCalibration.v1"

    private static func loadCalibration() -> TriggerCalibration {
        guard let data = UserDefaults.standard.data(forKey: calibrationKey),
              let value = try? JSONDecoder().decode(TriggerCalibration.self, from: data) else { return TriggerCalibration() }
        return value
    }

    private static func saveCalibration(_ value: TriggerCalibration) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: calibrationKey) }
    }

    /// Teaches `instrument` from the hit nearest the playhead (within 150 ms). False if none was found.
    func teach(_ instrument: DrumInstrument) -> Bool {
        guard let analysis = hitAnalysis, let audio = extracted else { return false }
        let seconds = player.currentTime().seconds - audio.startTime.seconds
        guard seconds.isFinite, seconds >= 0 else { return false }
        let frame = Int64(seconds * audio.sampleRate)
        guard let onset = analysis.onsetNear(frame: frame, within: Int64(0.15 * audio.sampleRate)),
              let features = analysis.features(at: onset) else { return false }
        calibration.add(features, for: instrument)
        return true
    }

    func forget(_ instruments: [DrumInstrument]) {
        var updated = calibration
        for i in instruments { updated.forget(i) }
        calibration = updated
    }
    var listenMode: ListenMode = .processed {
        didSet { player.currentItem?.audioMix = preview?.audioMix(for: listenMode) }
    }

    let player = AVPlayer()
    @ObservationIgnored private var preview: PreviewComposition?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var playingSlot = 0
    @ObservationIgnored private var renderInFlight = false
    @ObservationIgnored private var renderAgain = false
    @ObservationIgnored private var store: ProjectStore?

    // MARK: Import

    /// `securityScoped` is true for URLs from the Files importer.
    func importMovie(from url: URL, securityScoped: Bool) async {
        renderTask?.cancel()
        player.replaceCurrentItem(with: nil)
        preview = nil; render = nil; extracted = nil; syncReport = nil; lastExportURL = nil; originalVerified = nil
        hitAnalysis = nil; hits = []; edits = HitEdits()
        motionGrid = nil; videoAspect = nil; placingDot = nil
        phase = .importing
        let accessing = securityScoped && url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let store = try self.store ?? ProjectStore.defaultStore()
            self.store = store
            let project = try await Task.detached { try store.importOriginal(from: url) }.value
            self.project = project
            let audio = try await AudioExtractor.extract(from: project.originalURL, to: project.extractedAudioURL)
            extracted = audio
            let audioURL = audio.fileURL
            let kickBand = triggers.detectionBand(for: .kick)
            let snareBand = triggers.detectionBand(for: .snare)
            hitAnalysis = try await Task.detached(priority: .userInitiated) {
                try HitAnalysis.analyze(fileURL: audioURL, kickBand: kickBand, snareBand: snareBand)
            }.value
            updateHits()
            readVideoForDots(project.originalURL)
            await renderNow()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Reads a coarse copy of the video in the background so the dots can see movement.
    private func readVideoForDots(_ videoURL: URL) {
        isReadingVideo = true
        Task { [weak self] in
            let grid = try? await Task.detached(priority: .utility) {
                try await MotionGrid.read(videoURL: videoURL)
            }.value
            guard let self, self.project?.originalURL == videoURL else { return }
            self.motionGrid = grid
            self.videoAspect = grid?.displayAspect
            self.isReadingVideo = false
            self.updateHits()
            self.scheduleRender()
        }
    }

    private func updateHits() {
        var evidence: DotEvidence?
        if let grid = motionGrid, !dots.activeZones.isEmpty, let audio = extracted {
            let start = audio.startTime.seconds
            evidence = DotEvidence(grid: grid, settings: dots, audioStartSeconds: start.isFinite ? start : 0)
        }
        let detected = hitAnalysis?.hits(settings: triggers, calibration: calibration, dots: evidence) ?? []
        hits = edits.apply(to: detected, sampleRate: extracted?.sampleRate ?? 48_000)
    }

    // MARK: Process + preview

    private func scheduleRender() {
        guard extracted != nil, !phase.isBusyExporting else { return }
        renderTask?.cancel()
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350)) // debounce slider drags
            guard !Task.isCancelled else { return }
            await self?.renderNow()
        }
    }

    /// Renders are serialized: one at a time, always into the slot the player is not using.
    /// A settings change during a render queues exactly one follow-up render.
    func renderNow() async {
        guard project != nil, extracted != nil else { return }
        if renderInFlight { renderAgain = true; return }
        renderInFlight = true
        defer { renderInFlight = false }
        repeat {
            renderAgain = false
            await renderOnce()
        } while renderAgain
    }

    private func renderOnce() async {
        guard let project, let extracted else { return }
        phase = .processing
        let settings = self.settings
        // Bypass renders the room mic only (no effects, no samples), as a check of the pipeline itself.
        let layer: SampleLayer? = settings.processingBypassed
            ? nil : SampleLayer(hits: hits, settings: triggers, sampleRate: extracted.sampleRate)
        let slot = playingSlot + 1
        let url = project.renderURL(slot: slot)
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try OfflineRenderer.render(extracted, settings: settings, to: url, sampleLayer: layer)
            }.value
            let newPreview = try await PreviewBuilder.build(sourceURL: project.originalURL, processedAudioURL: result.fileURL,
                                                            audioStart: extracted.startTime)
            let hadItem = player.currentItem != nil
            let resumeAt = player.currentTime()
            let wasPlaying = player.rate != 0
            player.replaceCurrentItem(with: newPreview.makePlayerItem(mode: listenMode))
            // Only resume a real earlier position. The completion-handler seek throws (and aborts
            // the app) when the new item is not ready to play yet; this form waits for it instead.
            if hadItem, resumeAt.isNumeric, resumeAt > .zero {
                resume(at: resumeAt)
            }
            if wasPlaying { player.play() }
            preview = newPreview
            render = result
            playingSlot = slot
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Synchronous on purpose: inside an async function Swift would pick the async `seek`
    /// overload, which is the completion-handler form that throws before the item is ready.
    private func resume(at time: CMTime) {
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: Export

    func export() async {
        guard let project, let extracted, let render else { return }
        renderTask?.cancel()
        player.pause()
        phase = .exporting(0)
        syncReport = nil
        do {
            let result = try await VideoExporter.export(
                sourceURL: project.originalURL, processedAudioURL: render.fileURL,
                audioStart: extracted.startTime, to: project.nextExportURL(),
                progress: { value in Task { @MainActor [weak self] in
                    if case .exporting = self?.phase { self?.phase = .exporting(value) }
                } })
            lastExportURL = result.fileURL
            originalVerified = try store?.verifyOriginal(project)
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func measureSync() async {
        guard let project, let lastExportURL else { return }
        isMeasuringSync = true
        defer { isMeasuringSync = false }
        do {
            syncReport = try await SyncAnalyzer.measure(originalURL: project.originalURL, exportedURL: lastExportURL)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func fail(_ message: String) { phase = .failed(message) }

    func dismissError() {
        phase = render != nil ? .ready : .empty
    }
}

private extension ProjectModel.Phase {
    var isBusyExporting: Bool { if case .exporting = self { return true } else { return false } }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: renderOnce only resumes a real earlier
// position and uses the seek form without a completion handler (the first import crashed on iPhone).
// 2026-11-27 — Claude (Claude Code), owner-approved: moved that seek into the synchronous resume(at:)
// helper (cloud run #3 failed to compile: the async overload was chosen).
// 2026-11-28 — Claude (Claude Code), owner-approved: 1B triggers — hit analysis after import, hits
// re-picked when trigger settings change, sample layer passed to the render (off when bypassed).
// 2026-11-28 — Claude (Claude Code), owner-approved: 1C — saved drum calibration with teach/forget;
// hits are labelled with it.
// 2026-11-28 — Claude (Claude Code), owner-approved: kick/snare detection filters — retuned stems are
// rebuilt in the background (debounced), and separationDB reports how far hits stand out.
// 2026-11-28 — Claude (Claude Code), owner-approved: hybrid visual dots — saved dots, background video read,
// placeDot, dot evidence passed to hit labelling, hasHit for flashing dots.
// 2026-11-28 — Claude (Claude Code), owner-approved: Hits tool support — edits, cached waveforms, seek,
// add/remove/relabel hits, moveDot.
