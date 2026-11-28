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
                    HStack {
                        Text("Sample").font(.subheadline)
                        Spacer()
                        Picker("Sample", selection: settings.sampleVariant) {
                            ForEach(Array(SampleBank.variantNames(for: instrument).enumerated()), id: \.offset) { item in
                                Text(item.element).tag(item.offset)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Theme.bone)
                        .accessibilityLabel("\(instrument.label) sample")
                    }
                    .frame(minHeight: 44)
                    SliderRow(label: "Sensitivity", value: settings.sensitivity, range: 0...100, format: "%.0f %%")
                }
                SliderRow(label: "Blend", value: settings.blend, range: 0...100, format: "%.0f %%")
                if instrument.group == .kickSnare {
                    detectionFilter(instrument)
                }
            }
            .disabled(!settings.wrappedValue.enabled)
        }
    }

    /// Hidden detection stem for kick or snare: low and high cut, how far hits stand out, reset.
    private func detectionFilter(_ instrument: DrumInstrument) -> some View {
        let band = model.triggers.detectionBand(for: instrument)
        let low = Binding<Float>(
            get: { model.triggers.detectionBand(for: instrument).low },
            set: { value in
                let high = model.triggers.detectionBand(for: instrument).high
                model.triggers[instrument].detectionLow = min(value, high / 1.25)
            })
        let high = Binding<Float>(
            get: { model.triggers.detectionBand(for: instrument).high },
            set: { value in
                let low = model.triggers.detectionBand(for: instrument).low
                model.triggers[instrument].detectionHigh = max(value, low * 1.25)
            })
        let separation = model.separationDB(instrument)
        let isDefault = band == instrument.defaultDetectionBand
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 0) {
                FrequencyRow(label: "Low cut", hertz: low, range: 20...8000)
                FrequencyRow(label: "High cut", hertz: high, range: 60...16000)
                HStack(spacing: 8) {
                    Text(separation.map { String(format: "Hits stand out by %.0f dB", $0) } ?? "No hits found on this stem")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.muted)
                    if model.isRetuning { ProgressView().controlSize(.mini).tint(Theme.bone) }
                    Spacer()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.surface)
                        Capsule().fill(Theme.redBright)
                            .frame(width: geo.size.width * CGFloat(min(max((separation ?? 0) / 40, 0), 1)))
                    }
                }
                .frame(height: 6)
                .padding(.vertical, 6)
                .accessibilityHidden(true)
                Text("This filtered copy is only used to find \(instrument.label.lowercased()) hits; it is never heard. Move the cuts to keep the \(instrument.label.lowercased()) and lose other drums, and watch the number go up.")
                    .font(.caption2)
                    .foregroundStyle(Theme.muted)
                if !isDefault {
                    Button {
                        model.triggers[instrument].detectionLow = nil
                        model.triggers[instrument].detectionHigh = nil
                    } label: {
                        Text("Reset filter").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(OutlineButtonStyle())
                    .padding(.top, 6)
                }
            }
            .padding(.top, 4)
        } label: {
            Text("Detection filter (not heard) · \(bandText(band))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.bone)
        }
        .tint(Theme.muted)
        .padding(.vertical, 4)
    }

    private func bandText(_ band: DetectionBand) -> String {
        func hz(_ v: Float) -> String { v >= 1000 ? String(format: "%.1fk", v / 1000) : String(format: "%.0f", v) }
        let lowOff = band.low <= 25, highOff = band.high >= 15000
        switch (lowOff, highOff) {
        case (true, true): return "full range"
        case (true, false): return "below \(hz(band.high)) Hz"
        case (false, true): return "above \(hz(band.low)) Hz"
        case (false, false): return "\(hz(band.low))–\(hz(band.high)) Hz"
        }
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved: new file for the 1B Triggers tool panel.
// 2026-11-28 — Claude (Claude Code), owner-approved: 1C — Kick & Snare, Toms and Cymbals tabs, group switches
// and sensitivity, Teach from the playhead, forget taught sounds.
// 2026-11-28 — Claude (Claude Code), owner-approved: kick/snare "Detection filter (not heard)" section with
// low/high cut, separation meter and reset.
// 2026-11-28 — Claude (Claude Code), owner-approved: Sample picker (5 kicks, 5 snares) on the Kick and Snare rows.
