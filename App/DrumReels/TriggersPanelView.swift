import SwiftUI
import DrumReelsCore

enum TriggerTab: String, CaseIterable, Identifiable {
    case kickSnare = "Kick & Snare"
    case toms = "Toms"
    case cymbals = "Cymbals"
    var id: Self { self }

    var instruments: [DrumInstrument] {
        switch self {
        case .kickSnare: return [.kick, .snare]
        case .toms: return DrumInstrument.toms
        case .cymbals: return DrumInstrument.cymbals
        }
    }
}

/// Triggers tool panel (1B–1C): ten drums in three tabs. Each drum has on/off, sample blend and Teach;
/// kick and snare also have their own sensitivity; toms and cymbals share a group switch and sensitivity.
struct TriggersPanel: View {
    @Environment(ProjectModel.self) private var model
    @State private var tab: TriggerTab = .kickSnare
    @State private var message: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SubTabBar(items: TriggerTab.allCases, selection: $tab)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if model.extracted == nil {
                        Text("Import a take to find its drum hits.")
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
                        if let message {
                            Text(message)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(message.hasPrefix("Taught") ? Theme.ok : Theme.redBright)
                                .padding(.vertical, 4)
                        }
                        switch tab {
                        case .kickSnare:
                            EmptyView()
                        case .toms:
                            groupRow("All toms", isOn: $model.triggers.tomsEnabled, sensitivity: $model.triggers.tomsSensitivity)
                        case .cymbals:
                            groupRow("All cymbals", isOn: $model.triggers.cymbalsEnabled, sensitivity: $model.triggers.cymbalsSensitivity)
                        }
                        ForEach(tab.instruments) { instrument in
                            channel(instrument)
                            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 2)
                        }
                        Text(helpText)
                            .font(.caption2)
                            .foregroundStyle(Theme.muted)
                            .padding(.top, 6)
                        if tab.instruments.contains(where: { model.calibration.isTaught($0) }) {
                            Button {
                                model.forget(tab.instruments)
                                message = nil
                            } label: {
                                Text("Forget taught sounds on this tab").frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(OutlineButtonStyle())
                            .padding(.top, 6)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
        }
        .onChange(of: tab) { _, _ in message = nil }
    }

    private var helpText: String {
        switch tab {
        case .kickSnare:
            return "Kick and snare work without teaching. Teach them too if cymbals or toms get taken for them. Hits show as white ticks on the timeline."
        case .toms, .cymbals:
            return "To teach a drum: drag the timeline so the playhead sits on a clear hit of that drum (just after it is fine), then tap Teach. Do it 3 or more times on different hits. Taught sounds are kept for future takes. A drum is only triggered once it has been taught."
        }
    }

    private func binding(_ instrument: DrumInstrument) -> Binding<TriggerChannelSettings> {
        Binding(get: { model.triggers[instrument] }, set: { model.triggers[instrument] = $0 })
    }

    private func groupRow(_ title: String, isOn: Binding<Bool>, sensitivity: Binding<Float>) -> some View {
        VStack(spacing: 0) {
            ToggleRow(label: title, isOn: isOn)
            SliderRow(label: "Sensitivity", value: sensitivity, range: 0...100, format: "%.0f %%")
                .disabled(!isOn.wrappedValue)
            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 2)
        }
    }

    private func channel(_ instrument: DrumInstrument) -> some View {
        let settings = binding(instrument)
        let taught = model.calibration.count(instrument)
        let needsTeaching = instrument.group != .kickSnare && taught == 0
        let count = model.hits.filter { $0.instrument == instrument }.count
        let status: String
        if !settings.wrappedValue.enabled {
            status = "off"
        } else if needsTeaching {
            status = "teach to use"
        } else {
            status = "\(count) hits" + (taught > 0 ? " · taught \(taught)×" : "")
        }
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(instrument.label).font(.subheadline.weight(.semibold))
                Text(status)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                Button {
                    if model.teach(instrument) {
                        message = "Taught \(instrument.label) (\(model.calibration.count(instrument))×)."
                    } else {
                        message = "No clear hit near the playhead. Move it onto a \(instrument.label) hit and try again."
                    }
                } label: {
                    Text("Teach")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                }
                .buttonStyle(OutlineButtonStyle())
                .padding(.vertical, 4)
                .accessibilityLabel("Teach \(instrument.label) from the playhead")
                Toggle(instrument.label, isOn: settings.enabled)
                    .labelsHidden()
                    .tint(Theme.red)
                    .accessibilityLabel("\(instrument.label) trigger")
            }
            .frame(minHeight: 44)
            Group {
                if instrument.group == .kickSnare {
                    SliderRow(label: "Sensitivity", value: settings.sensitivity, range: 0...100, format: "%.0f %%")
                }
                SliderRow(label: "Blend", value: settings.blend, range: 0...100, format: "%.0f %%")
            }
            .disabled(!settings.wrappedValue.enabled)
        }
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved: new file for the 1B Triggers tool panel.
// 2026-11-28 — Claude (Claude Code), owner-approved: 1C — Kick & Snare, Toms and Cymbals tabs, group switches
// and sensitivity, Teach from the playhead, forget taught sounds.
