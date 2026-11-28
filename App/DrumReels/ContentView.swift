import SwiftUI
import PhotosUI
import DrumReelsCore

/// Tools in the bottom bar. Only built features get a tool; Triggers, Mixer and Edit come later.
enum Tool: String, CaseIterable, Identifiable {
    case kit = "Kit"
    case triggers = "Triggers"
    case hits = "Hits"
    case sync = "Sync"
    var id: Self { self }

    var icon: String {
        switch self {
        case .kit: return "slider.horizontal.3"
        case .triggers: return "target"
        case .hits: return "chart.bar.xaxis"
        case .sync: return "waveform"
        }
    }
}

/// CapCut-style screen: the video, transport and timeline stay on screen; the bottom bar and the
/// sub-tabs only swap the tool panel between the timeline and the bar.
struct ContentView: View {
    @Environment(ProjectModel.self) private var model
    @State private var pickerItem: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFileImporter = false
    @State private var tool: Tool = .kit

    var body: some View {
        VStack(spacing: 0) {
            topBar
            stage
            TransportBar(player: model.player, enabled: model.render != nil)
            TimelineStrip(player: model.player, hasTake: model.render != nil, listenMode: model.listenMode,
                          marks: hitMarks)
            Group {
                switch tool {
                case .kit: KitPanel()
                case .triggers: TriggersPanel()
                case .hits: HitsPanel()
                case .sync: SyncPanel(onExport: export)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.panel)
            toolBar
        }
        .background(Theme.ground.ignoresSafeArea())
        .foregroundStyle(Theme.bone)
        .tint(Theme.red)
        .preferredColorScheme(.dark)
        .photosPicker(isPresented: $showPhotos, selection: $pickerItem, matching: .videos,
                      preferredItemEncoding: .current)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.movie]) { result in
            if case .success(let url) = result {
                tool = .kit
                Task { await model.importMovie(from: url, securityScoped: true) }
            }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            tool = .kit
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

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            importMenu {
                Image(systemName: "plus")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Import a take")
            Spacer()
            Text("Drum Reels")
                .font(.system(size: 24, weight: .bold, design: .serif))
            Spacer()
            Button(action: export) {
                Text("Export")
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .foregroundStyle(canExport ? Color.white : Theme.muted)
                    .background(canExport ? Theme.red : Theme.outline, in: Capsule())
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .disabled(!canExport)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
    }

    private func importMenu<L: View>(@ViewBuilder label: () -> L) -> some View {
        Menu {
            Button { showPhotos = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
            Button { showFileImporter = true } label: { Label("From Files", systemImage: "folder") }
        } label: {
            label()
        }
        .disabled(model.phase.isBusy)
    }

    // MARK: Video stage

    private var stage: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if model.project != nil {
                PlayerView(player: model.player)
                DotsOverlay()
            } else {
                emptyState
            }
            if model.render != nil {
                listenSwitch.padding(.bottom, 12)
            }
        }
        .frame(height: 270)
        .clipped()
        .overlay {
            if let text = busyText {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.bone)
                    Text(text).font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.ground.opacity(0.85), in: Capsule())
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.badge.plus").font(.largeTitle).foregroundStyle(Theme.muted)
            Text("Import a drum take to begin").font(.callout).foregroundStyle(Theme.muted)
            importMenu {
                Text("Import")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 20)
                    .frame(height: 44)
                    .background(Theme.red, in: Capsule())
            }
        }
    }

    /// Original (purple) / Processed (red). Exactly one is audible at a time.
    private var listenSwitch: some View {
        HStack(spacing: 0) {
            listenPill("Original", .original, fill: Theme.purpleFill, idleText: Theme.purple)
            listenPill("Processed", .processed, fill: Theme.red, idleText: Theme.bone)
        }
        .padding(3)
        .background(Theme.ground.opacity(0.82), in: Capsule())
    }

    private func listenPill(_ title: String, _ mode: ListenMode, fill: Color, idleText: Color) -> some View {
        let selected = model.listenMode == mode
        return Button { model.listenMode = mode } label: {
            Text(title)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 16)
                .frame(height: 44)
                .foregroundStyle(selected ? Color.white : idleText)
                .background(selected ? fill : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Bottom tool bar

    private var toolBar: some View {
        HStack(spacing: 0) {
            ForEach(Tool.allCases) { item in
                let isOn = tool == item
                Button { tool = item } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon).font(.system(size: 20))
                        Text(item.rawValue).font(.caption2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .foregroundStyle(isOn ? Theme.redBright : Theme.muted)
                    .overlay(alignment: .top) {
                        if isOn { Rectangle().fill(Theme.red).frame(height: 2) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .frame(height: 64)
        .background(Theme.ground)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: State helpers

    private var canExport: Bool { model.render != nil && !model.phase.isBusy }

    /// Detected hits as positions along the take, for the timeline (none while bypassed).
    private var hitMarks: [HitMark] {
        guard let audio = model.extracted, audio.durationSeconds > 0, !model.settings.processingBypassed else { return [] }
        let totalFrames = audio.durationSeconds * audio.sampleRate
        return model.hits.map { HitMark(fraction: Double($0.frame) / totalFrames, isLow: $0.instrument == .kick || $0.instrument.group == .toms) }
    }

    /// Exports, then measures sync straight away so the result is ready on the Sync panel.
    private func export() {
        tool = .sync
        Task {
            await model.export()
            if model.phase == .ready, model.lastExportURL != nil {
                await model.measureSync()
            }
        }
    }

    private var busyText: String? {
        switch model.phase {
        case .importing: return "Importing…"
        case .processing: return "Processing…"
        case .exporting(let p): return "Exporting \(Int(p * 100))%"
        default: return nil
        }
    }

    private var errorMessage: String? { if case .failed(let m) = model.phase { return m } else { return nil } }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { model.dismissError() } })
    }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: replaced the Form screen with the chosen
// CapCut-style layout (fixed video, transport and timeline; Kit and Sync tool panels; red accent).
// Import, listen, processing, export, original check and sync measurement behave as before.
// 2026-11-27 — Claude (Claude Code), owner-approved: v0.4 shortens the video area (318 → 270 pt) so
// the panel shows more, and measures sync automatically after each export.
// 2026-11-28 — Claude (Claude Code), owner-approved: added the Triggers tool (1B) and hit marks on the timeline.
// 2026-11-28 — Claude (Claude Code), owner-approved: timeline ticks put kick and toms low, snare and cymbals high.
// 2026-11-28 — Claude (Claude Code), owner-approved: visual dots drawn over the video (DotsOverlay).
// 2026-11-28 — Claude (Claude Code), owner-approved: Hits tool in the bottom bar.
