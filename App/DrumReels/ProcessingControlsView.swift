import SwiftUI
import DrumReelsCore

/// Whole-kit strip controls: Level, EQ, Compressor, Reverb. Each section has its own on/off.
struct ProcessingControlsView: View {
    @Binding var settings: KitStripSettings

    var body: some View {
        Section("Kit · Level") {
            slider("Level", $settings.levelDB, -24...12, "%+.1f dB")
        }
        Section {
            Toggle("EQ", isOn: $settings.eqEnabled)
            ForEach(settings.eqBands.indices, id: \.self) { i in
                slider("\(settings.eqBands[i].name) (\(hz(settings.eqBands[i].frequency)))",
                       $settings.eqBands[i].gainDB, -18...18, "%+.1f dB")
                    .disabled(!settings.eqEnabled)
            }
        } header: { Text("Kit · EQ") }
        Section {
            Toggle("Compressor", isOn: $settings.compressorEnabled)
            Group {
                slider("Threshold", $settings.compressor.thresholdDB, -40...0, "%.0f dB")
                slider("Headroom", $settings.compressor.headroomDB, 0.5...20, "%.1f dB")
                slider("Attack", $settings.compressor.attackSeconds, 0.0005...0.05, "%.4f s")
                slider("Release", $settings.compressor.releaseSeconds, 0.02...1, "%.2f s")
                slider("Makeup", $settings.compressor.makeupGainDB, 0...18, "%+.1f dB")
            }
            .disabled(!settings.compressorEnabled)
        } header: { Text("Kit · Compressor") }
        Section {
            Toggle("Reverb", isOn: $settings.reverbEnabled)
            Group {
                Picker("Room", selection: $settings.reverb.room) {
                    ForEach(ReverbSettings.Room.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                slider("Mix", $settings.reverb.wetPercent, 0...60, "%.0f %%")
            }
            .disabled(!settings.reverbEnabled)
        } header: { Text("Kit · Reverb") }
    }

    private func slider(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, _ format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: format, value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }

    private func hz(_ f: Float) -> String { f >= 1000 ? String(format: "%.0f kHz", f / 1000) : String(format: "%.0f Hz", f) }
}
