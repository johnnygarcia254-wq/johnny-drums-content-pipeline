import SwiftUI
import DrumReelsCore

enum SyncTab: String, CaseIterable, Identifiable {
    case sync = "Sync check"
    case details = "Take details"
    var id: Self { self }
}

/// Sync tool panel: export progress, original check, sync measurement and sharing.
struct SyncPanel: View {
    @Environment(ProjectModel.self) private var model
    let onExport: () -> Void
    @State private var tab: SyncTab = .sync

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
            if let verified = model.originalVerified {
                Label(verified ? "Original unchanged · SHA-256 match" : "Original changed!",
                      systemImage: verified ? "checkmark.shield" : "exclamationmark.shield")
                    .font(.footnote)
                    .foregroundStyle(verified ? Theme.ok : Theme.redBright)
            }
            if let report = model.syncReport {
                SyncStats(report: report)
            }
            if model.isMeasuringSync {
                ProgressView("Measuring sync…").tint(Theme.bone).font(.footnote)
            }
            HStack(spacing: 8) {
                Button {
                    Task { await model.measureSync() }
                } label: {
                    Text(model.syncReport == nil ? "Measure sync" : "Measure again")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(OutlineButtonStyle())
                .disabled(model.isMeasuringSync || model.phase.isBusy)
                ShareLink(item: url) {
                    Text("Save / Share").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(OutlineButtonStyle())
            }
        } else if model.render != nil {
            Text("Export the reel, then measure sync at its start and end.")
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

/// Start, end, drift and match, with a green "Reliable" badge only when both windows are reliable.
struct SyncStats: View {
    let report: SyncReport

    var body: some View {
        let reliable = report.start.isReliable && report.end.isReliable
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                stat("Start", ms(report.start.offsetMilliseconds))
                stat("End", ms(report.end.offsetMilliseconds))
                stat("Drift", ms(report.driftMilliseconds))
                stat("Match", String(format: "%.2f", min(report.start.correlation, report.end.correlation)))
            }
            Text(reliable ? "Reliable" : "Unreliable: low match or at the search limit")
                .font(.caption.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundStyle(reliable ? Theme.okText : Color.white)
                .background(reliable ? Theme.ok : Theme.red, in: Capsule())
            Text(String(format: "Video start Δ %.2f ms · duration Δ %.2f ms",
                        report.videoStartDeltaMilliseconds, report.videoDurationDeltaMilliseconds))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.muted)
            Text("Proposed target: within ±1 ms at the start and the end. \(report.method)")
                .font(.caption2)
                .foregroundStyle(Theme.muted)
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
