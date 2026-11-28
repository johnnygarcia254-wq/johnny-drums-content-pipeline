import SwiftUI
import DrumReelsCore

enum TriggerTab: String, CaseIterable, Identifiable {
    case kickSnare = "Kick & Snare"
    var id: Self { self }
}

/// Triggers tool panel (milestone 1B, first slice): kick and snare, each with on/off,
/// sensitivity and sample blend, and the number of hits found.
struct TriggersPanel: View {
    @Environment(ProjectModel.self) private var model
    @State private var tab: TriggerTab = .kickSnare

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SubTabBar(items: TriggerTab.allCases, selection: $tab)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if model.extracted == nil {
                        Text("Import a take to find its kick and snare hits.")
                            .font(.footnote)
                            .foregroundStyle(Theme.muted)
                            .padding(.top, 24)
                    } else {
                        if model.settings.processingBypassed {
                            Label("Bypass is on, so the samples are off. Turn it off in Kit to hear them.",
                                  systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(Theme.muted)
                                .padding(.vertical, 6)
                        }
                        channel("Kick", .kick, $model.triggers.kick)
                        Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 4)
                        channel("Snare", .snare, $model.triggers.snare)
                        Text("First version: hits are found from the room mic, and the samples are simple built-in sounds. Cymbals can be taken for snare hits; lower Snare sensitivity if you hear extra snares. The white ticks on the timeline show the hits (kick below, snare above).")
                            .font(.caption2)
                            .foregroundStyle(Theme.muted)
                            .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
        }
    }

    private func channel(_ name: String, _ instrument: DrumInstrument,
                         _ settings: Binding<TriggerChannelSettings>) -> some View {
        let count = model.hits.filter { $0.instrument == instrument }.count
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(name).font(.subheadline.weight(.semibold))
                Text(settings.wrappedValue.enabled ? "\(count) hits" : "off")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)
                Spacer()
                Toggle(name, isOn: settings.enabled)
                    .labelsHidden()
                    .tint(Theme.red)
                    .accessibilityLabel("\(name) trigger")
            }
            .frame(minHeight: 44)
            Group {
                SliderRow(label: "Sensitivity", value: settings.sensitivity, range: 0...100, format: "%.0f %%")
                SliderRow(label: "Blend", value: settings.blend, range: 0...100, format: "%.0f %%")
            }
            .disabled(!settings.wrappedValue.enabled)
        }
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved: new file for the 1B Triggers tool panel.
