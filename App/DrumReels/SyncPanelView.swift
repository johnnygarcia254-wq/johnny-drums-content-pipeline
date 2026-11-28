import SwiftUI
import Photos
import DrumReelsCore

enum SyncTab: String, CaseIterable, Identifiable {
    case sync = "Sync check"
    case details = "Take details"
    var id: Self { self }
}

enum SaveStatus: Equatable {
    case idle, saving, saved
    case failed(String)
}

/// Sync tool panel: Save to Photos and Share first, then the original check and sync measurement.
struct SyncPanel: View {
    @Environment(ProjectModel.self) private var model
    let onExport: () -> Void
    @State private var tab: SyncTab = .sync
    @State private var saveStatus: SaveStatus = .idle

    var body: some View {
        VStack(spacing: 0) {
            SubTabBar(items: SyncTab.allCases, selection: $tab)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch tab {
                    case .sync: syncContent
                    case .details: details
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
        }
        .onChange(of: model.lastExportURL) { _, _ in saveStatus = .idle }
    }

    private var exportProgress: Double? {
        if case .exporting(let p) = model.phase { return p } else { return nil }
    }

    @ViewBuilder private var syncContent: some View {
        if let p = exportProgress {
            ProgressView("Exporting…", value: p)
                .tint(Theme.red)
                .font(.footnote)
        }
        if let url = model.lastExportURL {
            HStack(spacing: 8) {
                Button {
                    Task { await saveToPhotos(url) }
                } label: {
                    Text(saveStatus == .saved ? "Saved to Photos" : "Save to Photos")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(FilledButtonStyle())
                .disabled(saveStatus == .saving || saveStatus == .saved || model.phase.isBusy)
                ShareLink(item: url) {
                    Text("Share").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(OutlineButtonStyle())
            }
            saveMessage
            if let verified = model.originalVerified {
                Label(verified ? "Original unchanged · SHA-256 match" : "Original changed!",
                      systemImage: verified ? "checkmark.shield" : "exclamationmark.shield")
                    .font(.footnote)
                    .foregroundStyle(verified ? Theme.ok : Theme.redBright)
            }
            if model.isMeasuringSync {
                ProgressView("Measuring sync…").tint(Theme.bone).font(.footnote)
            }
            if let report = model.syncReport {
                SyncStats(report: report)
            }
            Button {
                Task { await model.measureSync() }
            } label: {
                Text(model.syncReport == nil ? "Measure sync" : "Measure again")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(OutlineButtonStyle())
            .disabled(model.isMeasuringSync || model.phase.isBusy)
        } else if model.render != nil {
            Text("Export the reel. You can then save it to Photos, and the app checks its sync at the start and the end.")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            Button(action: onExport) {
                Text("Export reel").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(FilledButtonStyle())
            .disabled(model.phase.isBusy)
        } else {
            Text("Import a take first.")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder private var saveMessage: some View {
        switch saveStatus {
        case .idle:
            EmptyView()
        case .saving:
            ProgressView("Saving to Photos…").tint(Theme.bone).font(.footnote)
        case .saved:
            Label("Saved to your Photos library.", systemImage: "checkmark.circle")
                .font(.footnote)
                .foregroundStyle(Theme.ok)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(Theme.redBright)
        }
    }

    /// Adds the exported file to Photos (add-only permission). The copy in the app stays as a backup.
    private func saveToPhotos(_ url: URL) async {
        saveStatus = .saving
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            saveStatus = .failed("Photos access is off. Allow it in Settings › Privacy & Security › Photos › Drum Reels.")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
            saveStatus = .saved
        } catch {
            saveStatus = .failed("Could not save to Photos: \(error.localizedDescription)")
        }
    }

    @ViewBuilder private var details: some View {
        if let project = model.project {
            detailRow("Original", project.record.originalFilename)
            if let audio = model.extracted {
                detailRow("Audio", "\(Int(audio.sampleRate)) Hz · \(audio.sourceChannelCount == 1 ? "mono" : "stereo")")
                detailRow("Length", String(format: "%.1f s", audio.durationSeconds))
            }
            if let render = model.render {
                detailRow("Latency compensated", "\(render.compensatedLatencyFrames) samples")
            }
            if let url = model.lastExportURL {
                detailRow("Last export", url.lastPathComponent)
            }
        } else {
            Text("No take loaded.").font(.footnote).foregroundStyle(Theme.muted)
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .frame(minHeight: 32)
    }
}

/// Start, end, drift and match. A window with no usable peak shows "n/a" instead of a number,
/// and the green "Reliable" badge appears only when both windows are reliable.
struct SyncStats: View {
    let report: SyncReport

    var body: some View {
        let startOK = report.start.isReliable
        let endOK = report.end.isReliable
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                stat("Start", startOK ? ms(report.start.offsetMilliseconds) : "n/a")
                stat("End", endOK ? ms(report.end.offsetMilliseconds) : "n/a")
                stat("Drift", startOK && endOK ? ms(report.driftMilliseconds) : "n/a")
                stat("Match", String(format: "%.2f", min(report.start.correlation, report.end.correlation)))
            }
            Text(badgeText(startOK: startOK, endOK: endOK))
                .font(.caption.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundStyle(startOK && endOK ? Theme.okText : Color.white)
                .background(startOK && endOK ? Theme.ok : Theme.red, in: Capsule())
            Text("Measured at \(clockString(report.start.windowStartSeconds)) and \(clockString(report.end.windowStartSeconds)) · video start Δ \(String(format: "%.2f", report.videoStartDeltaMilliseconds)) ms · length Δ \(String(format: "%.2f", report.videoDurationDeltaMilliseconds)) ms")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.muted)
            Text("Proposed target: within ±1 ms at the start and the end. \(report.method)")
                .font(.caption2)
                .foregroundStyle(Theme.muted)
        }
    }

    private func badgeText(startOK: Bool, endOK: Bool) -> String {
        switch (startOK, endOK) {
        case (true, true): return "Reliable"
        case (false, true): return "Start not measurable: no clear hits found"
        case (true, false): return "End not measurable: no clear hits found"
        case (false, false): return "Not measurable: no clear hits found"
        }
    }

    private func ms(_ value: Double) -> String { String(format: "%+.2f ms", value) }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Theme.muted)
            Text(value)
                .font(.footnote.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: new file; the Sync tool panel replaces the
// old Export section and SyncReportView (same actions and values, new layout).
// 2026-11-27 — Claude (Claude Code), owner-approved: v0.4 puts Save to Photos and Share at the top,
// shows "n/a" for a window with no usable peak, and names where each window was measured.
