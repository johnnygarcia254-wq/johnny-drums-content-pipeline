import SwiftUI
import AVKit
import PhotosUI
import DrumReelsCore

struct ContentView: View {
    @Environment(ProjectModel.self) private var model
    @State private var pickerItem: PhotosPickerItem?
    @State private var showFileImporter = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    VideoPlayer(player: model.player)
                        .frame(height: 320)
                        .overlay { if model.project == nil { emptyPlaceholder } }
                    statusRow
                }

                Section("1 · Import") {
                    PhotosPicker(selection: $pickerItem, matching: .videos, preferredItemEncoding: .current) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { showFileImporter = true } label: { Label("Choose from Files", systemImage: "folder") }
                    if let project = model.project {
                        LabeledContent("Original", value: project.record.originalFilename)
                        if let audio = model.extracted {
                            LabeledContent("Audio", value: "\(Int(audio.sampleRate)) Hz · \(audio.sourceChannelCount == 1 ? "mono" : "stereo") · \(String(format: "%.1f", audio.durationSeconds)) s")
                        }
                    }
                }
                .disabled(model.phase.isBusy)

                if model.extracted != nil {
                    Section("2 · Listen") {
                        Picker("Preview", selection: $model.listenMode) {
                            Text("Original").tag(ListenMode.original)
                            Text("Processed").tag(ListenMode.processed)
                        }
                        .pickerStyle(.segmented)
                        Toggle("Bypass processing", isOn: $model.settings.processingBypassed)
                        if let render = model.render {
                            LabeledContent("Latency compensated", value: "\(render.compensatedLatencyFrames) samples")
                            if render.clips {
                                Label("Processed peak is above 0 dBFS; lower Level to avoid clipping in the export.",
                                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            }
                        }
                    }

                    ProcessingControlsView(settings: $model.settings)
                        .disabled(model.settings.processingBypassed || isExporting)

                    exportSection
                }
            }
            .navigationTitle("Drum Reels")
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.movie]) { result in
                if case .success(let url) = result {
                    Task { await model.importMovie(from: url, securityScoped: true) }
                }
            }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task {
                    do {
                        if let movie = try await item.loadTransferable(type: PickedMovie.self) {
                            await model.importMovie(from: movie.url, securityScoped: false)
                        }
                    } catch {
                        model.fail("Could not load the video from Photos: \(error.localizedDescription)")
                    }
                    pickerItem = nil
                }
            }
            .alert("Something went wrong", isPresented: errorBinding, presenting: errorMessage) { _ in
                Button("OK") { model.dismissError() }
            } message: { Text($0) }
        }
    }

    private var isExporting: Bool { if case .exporting = model.phase { return true } else { return false } }

    private var errorMessage: String? { if case .failed(let m) = model.phase { return m } else { return nil } }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { model.dismissError() } })
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "video.badge.plus").font(.largeTitle)
            Text("Import a drum take to begin").font(.callout)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.05))
    }

    @ViewBuilder private var statusRow: some View {
        switch model.phase {
        case .empty: Text("No take loaded").foregroundStyle(.secondary)
        case .importing: ProgressView("Importing and extracting audio…")
        case .processing: ProgressView("Processing…")
        case .ready: Label("Ready", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .exporting(let p): ProgressView("Exporting…", value: p)
        case .failed(let m): Label(m, systemImage: "xmark.octagon").foregroundStyle(.red)
        }
    }

    @ViewBuilder private var exportSection: some View {
        Section("3 · Export") {
            Button {
                Task { await model.export() }
            } label: { Label("Export video with processed audio", systemImage: "square.and.arrow.up.on.square") }
            .disabled(model.render == nil || model.phase.isBusy)

            if let url = model.lastExportURL {
                ShareLink(item: url) { Label("Share / Save exported video", systemImage: "square.and.arrow.up") }
                if let verified = model.originalVerified {
                    Label(verified ? "Original unchanged (SHA-256 match)" : "Original changed!",
                          systemImage: verified ? "lock.shield" : "exclamationmark.shield")
                        .foregroundStyle(verified ? .green : .red)
                }
                Button {
                    Task { await model.measureSync() }
                } label: { Label("Measure sync (start and end)", systemImage: "waveform.badge.magnifyingglass") }
                .disabled(model.isMeasuringSync)
                if model.isMeasuringSync { ProgressView() }
                if let r = model.syncReport { SyncReportView(report: r) }
            }
        }
    }
}

struct SyncReportView: View {
    let report: SyncReport

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Start", report.start)
            row("End", report.end)
            Text(String(format: "Drift (end − start): %+.2f ms", report.driftMilliseconds))
            Text(String(format: "Video start Δ %.2f ms · duration Δ %.2f ms",
                        report.videoStartDeltaMilliseconds, report.videoDurationDeltaMilliseconds))
            Text(report.method).font(.caption2).foregroundStyle(.secondary)
        }
        .font(.footnote.monospacedDigit())
    }

    private func row(_ label: String, _ m: SyncMeasurement) -> some View {
        Text(String(format: "%@ @ %.1f s: %+.2f ms (r = %.2f)%@", label, m.windowStartSeconds, m.offsetMilliseconds,
                    m.correlation, m.isReliable ? "" : " — UNRELIABLE"))
            .foregroundStyle(m.isReliable ? Color.primary : Color.orange)
    }
}
