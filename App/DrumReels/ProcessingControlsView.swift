import SwiftUI
import DrumReelsCore

enum KitTab: String, CaseIterable, Identifiable {
    case level = "Level"
    case eq = "EQ"
    case compressor = "Compressor"
    case reverb = "Reverb"
    var id: Self { self }
}

/// Kit tool panel: sub-tabs for Level, EQ, Compressor and Reverb, plus the processing bypass.
struct KitPanel: View {
    @Environment(ProjectModel.self) private var model
    @State private var tab: KitTab = .eq

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SubTabBar(items: KitTab.allCases, selection: $tab)
            ScrollView {
                VStack(spacing: 2) {
                    if model.extracted == nil {
                        Text("Import a take to adjust the kit.")
                            .font(.footnote)
                            .foregroundStyle(Theme.muted)
                            .padding(.top, 24)
                    } else {
                        ToggleRow(label: "Bypass all processing", isOn: $model.settings.processingBypassed)
                        KitControls(tab: tab, settings: $model.settings)
                            .disabled(model.settings.processingBypassed || isExporting)
                            .opacity(model.settings.processingBypassed ? 0.45 : 1)
                        if let render = model.render, render.clips {
                            Label("Processed peak is above 0 dBFS. Lower Level to avoid clipping in the export.",
                                  systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(Theme.redBright)
                                .padding(.top, 6)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
        }
    }

    private var isExporting: Bool {
        if case .exporting = model.phase { return true } else { return false }
    }
}

/// The controls for one Kit sub-tab. Each effect keeps its own on/off switch.
struct KitControls: View {
    let tab: KitTab
    @Binding var settings: KitStripSettings

    var body: some View {
        switch tab {
        case .level:
            SliderRow(label: "Level", value: $settings.levelDB, range: -24...12, format: "%+.1f dB")
        case .eq:
            ToggleRow(label: "EQ on", isOn: $settings.eqEnabled)
            ForEach(settings.eqBands.indices, id: \.self) { i in
                SliderRow(label: "\(settings.eqBands[i].name)", value: $settings.eqBands[i].gainDB,
                          range: -18...18, format: "%+.1f dB")
                    .disabled(!settings.eqEnabled)
            }
        case .compressor:
            ToggleRow(label: "Compressor on", isOn: $settings.compressorEnabled)
            Group {
                SliderRow(label: "Threshold", value: $settings.compressor.thresholdDB, range: -40...0, format: "%.0f dB")
                SliderRow(label: "Headroom", value: $settings.compressor.headroomDB, range: 0.5...20, format: "%.1f dB")
                SliderRow(label: "Attack", value: $settings.compressor.attackSeconds, range: 0.0005...0.05, format: "%.4f s")
                SliderRow(label: "Release", value: $settings.compressor.releaseSeconds, range: 0.02...1, format: "%.2f s")
                SliderRow(label: "Makeup", value: $settings.compressor.makeupGainDB, range: 0...18, format: "%+.1f dB")
            }
            .disabled(!settings.compressorEnabled)
        case .reverb:
            ToggleRow(label: "Reverb on", isOn: $settings.reverbEnabled)
            Group {
                HStack {
                    Text("Room").font(.subheadline)
                    Spacer()
                    Picker("Room", selection: $settings.reverb.room) {
                        ForEach(ReverbSettings.Room.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(Theme.bone)
                }
                .frame(minHeight: 44)
                SliderRow(label: "Mix", value: $settings.reverb.wetPercent, range: 0...60, format: "%.0f %%")
            }
            .disabled(!settings.reverbEnabled)
        }
    }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: replaced the Form sections with the Kit tool
// panel (sub-tabs Level / EQ / Compressor / Reverb, red controls). Same settings and ranges as before.
