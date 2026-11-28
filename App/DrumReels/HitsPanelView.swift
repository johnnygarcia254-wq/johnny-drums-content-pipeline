import SwiftUI
import DrumReelsCore

/// Hits tool: a waveform with a marker at every trigger, one lane of ticks per drum, and tools to
/// inspect and fix hits. Everything is centred on the playhead and scrolls with playback; drag to scrub.
struct HitsPanel: View {
    @Environment(ProjectModel.self) private var model
    @State private var span: Double = 5
    @State private var source: WaveSource = .mix
    @State private var selected: DetectedHit?
    @State private var dragStart: Double?

    private let labelWidth: CGFloat = 58
    private let waveHeight: CGFloat = 84
    private let rowHeight: CGFloat = 24

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if model.extracted == nil {
                    Text("Import a take to see its hits.")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 24)
                } else {
                    controls
                    timeline
                    inspector
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Drums shown as lanes: those with hits or a dot, in kit order.
    private var rows: [DrumInstrument] {
        let present = Set(model.hits.map(\.instrument)).union(model.dots.zones.map(\.instrument))
        let list = DrumInstrument.allCases.filter { present.contains($0) }
        return list.isEmpty ? [.kick, .snare] : list
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 8) {
            Picker("Zoom", selection: $span) {
                Text("2 s").tag(2.0)
                Text("5 s").tag(5.0)
                Text("15 s").tag(15.0)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 170)
            Spacer()
            Picker("Waveform", selection: $source) {
                ForEach(WaveSource.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .tint(Theme.bone)
            .accessibilityLabel("Waveform source")
        }
        .frame(minHeight: 44)
    }

    // MARK: Timeline

    private var timeline: some View {
        let lanes = rows
        let height = waveHeight + 6 + CGFloat(lanes.count) * rowHeight
        return GeometryReader { geo in
            let laneWidth = max(geo.size.width - labelWidth, 1)
            TimelineView(.periodic(from: .now, by: 0.05)) { _ in
                let center = model.audioSeconds
                VStack(spacing: 6) {
                    HStack(spacing: 0) {
                        Text(source == .mix ? "Audio" : source.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: labelWidth, alignment: .leading)
                        waveCanvas(center: center)
                    }
                    .frame(height: waveHeight)
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(lanes) { instrument in
                                Text(instrument.label)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(dotColor(instrument))
                                    .frame(height: rowHeight)
                            }
                        }
                        .frame(width: labelWidth, alignment: .leading)
                        laneCanvas(center: center, lanes: lanes)
                    }
                    .frame(height: CGFloat(lanes.count) * rowHeight)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        if dragStart == nil { dragStart = model.audioSeconds; model.player.pause() }
                        let target = (dragStart ?? 0) - Double(value.translation.width / laneWidth) * span
                        model.seek(toAudioSeconds: target)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .onTapGesture(coordinateSpace: .local) { point in
                select(at: point, laneWidth: laneWidth, lanes: lanes)
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hits timeline")
        .accessibilityValue("\(model.hits.count) hits")
    }

    private func waveCanvas(center: Double) -> some View {
        let wave = model.waveform(source)
        let rate = model.extracted?.sampleRate ?? 48_000
        let hits = model.hits
        let picked = selected
        let window = span
        return Canvas { context, size in
            let w = size.width, mid = size.height / 2
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.surface))
            // Waveform: one bar per 2 pt, the loudest hop in that slice.
            if !wave.levels.isEmpty {
                var path = Path()
                let start = center - window / 2
                var px: CGFloat = 0
                while px < w {
                    let t0 = start + Double(px / w) * window
                    let t1 = start + Double((px + 2) / w) * window
                    let i0 = max(0, Int(t0 / wave.hopSeconds)), i1 = min(wave.levels.count, Int(t1 / wave.hopSeconds) + 1)
                    if i0 < i1 {
                        var top: Float = 0
                        for i in i0..<i1 { top = max(top, wave.levels[i]) }
                        let hgt = CGFloat(min(top / wave.peak, 1)) * (size.height - 4)
                        path.addRect(CGRect(x: px, y: mid - hgt / 2, width: 1.5, height: max(hgt, 0.5)))
                    }
                    px += 2
                }
                context.fill(path, with: .color(source == .mix ? Theme.purple.opacity(0.85) : Theme.redBright.opacity(0.8)))
            }
            // Trigger markers on the waveform.
            for hit in hits {
                let s = Double(hit.frame) / rate
                guard abs(s - center) <= window / 2 else { continue }
                let xp = CGFloat((s - (center - window / 2)) / window) * w
                let isPicked = picked == hit
                context.fill(Path(CGRect(x: xp - (isPicked ? 1.5 : 0.75), y: 0, width: isPicked ? 3 : 1.5, height: size.height)),
                             with: .color(dotColor(hit.instrument).opacity(isPicked ? 1 : 0.9)))
                context.fill(Path(ellipseIn: CGRect(x: xp - 3, y: 1, width: 6, height: 6)), with: .color(dotColor(hit.instrument)))
            }
            context.fill(Path(CGRect(x: w / 2 - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        }
    }

    private func laneCanvas(center: Double, lanes: [DrumInstrument]) -> some View {
        let rate = model.extracted?.sampleRate ?? 48_000
        let hits = model.hits
        let picked = selected
        let window = span
        let rowH = rowHeight
        return Canvas { context, size in
            let w = size.width
            for (row, instrument) in lanes.enumerated() {
                let y = CGFloat(row) * rowH
                context.fill(Path(CGRect(x: 0, y: y + 2, width: w, height: rowH - 4)),
                             with: .color(row % 2 == 0 ? Theme.surface : Theme.panel))
                for hit in hits where hit.instrument == instrument {
                    let s = Double(hit.frame) / rate
                    guard abs(s - center) <= window / 2 else { continue }
                    let xp = CGFloat((s - (center - window / 2)) / window) * w
                    let tick = CGRect(x: xp - 1.5, y: y + 4, width: 3, height: rowH - 8)
                    // Red = found by sound, white = decided by a dot, hollow white = fired by movement alone,
                    // green outline = your edit.
                    let color: Color = hit.byDot ? .white : Theme.redBright
                    if hit.fromMovement {
                        context.stroke(Path(tick), with: .color(.white), lineWidth: 1.5)
                    } else {
                        context.fill(Path(tick), with: .color(color.opacity(0.35 + 0.65 * Double(hit.velocity))))
                    }
                    if hit.edited { context.stroke(Path(tick.insetBy(dx: -1.5, dy: -1.5)), with: .color(Theme.ok), lineWidth: 1.5) }
                    if picked == hit { context.stroke(Path(tick.insetBy(dx: -3, dy: -2)), with: .color(.white), lineWidth: 2) }
                }
            }
            context.fill(Path(CGRect(x: w / 2 - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        }
    }

    /// Picks the nearest hit to a tap (in its lane, or on the waveform for any drum), within 12 pt.
    private func select(at point: CGPoint, laneWidth: CGFloat, lanes: [DrumInstrument]) {
        guard point.x > labelWidth, let rate = model.extracted?.sampleRate else { return }
        let center = model.audioSeconds
        let seconds = center - span / 2 + Double((point.x - labelWidth) / laneWidth) * span
        let tolerance = Double(12 / laneWidth) * span
        var pool = model.hits
        let laneTop = waveHeight + 6
        if point.y >= laneTop {
            let row = Int((point.y - laneTop) / rowHeight)
            guard row >= 0, row < lanes.count else { return }
            pool = pool.filter { $0.instrument == lanes[row] }
        }
        let nearest = pool.min { abs(Double($0.frame) / rate - seconds) < abs(Double($1.frame) / rate - seconds) }
        if let nearest, abs(Double(nearest.frame) / rate - seconds) <= tolerance {
            selected = nearest
        } else {
            selected = nil
        }
    }

    // MARK: Inspector

    @ViewBuilder private var inspector: some View {
        let rate = model.extracted?.sampleRate ?? 48_000
        if let pick = selected, model.hits.contains(pick) {
            let seconds = Double(pick.frame) / rate
            VStack(alignment: .leading, spacing: 6) {
                Text("\(pick.instrument.label) · \(preciseTime(seconds)) · strength \(Int(pick.velocity * 100))%")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text(pick.edited ? "Set by you" : pick.fromMovement ? "Found by its dot (stroke seen, matched to the sound)" : pick.byDot ? "Decided by a dot" : "Found by sound")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                HStack(spacing: 8) {
                    Menu {
                        ForEach(DrumInstrument.allCases) { instrument in
                            Button(instrument.label) { model.relabelHit(pick, to: instrument); selected = nil }
                        }
                    } label: {
                        Text("Change drum").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .menuStyle(.button)
                    .buttonStyle(OutlineButtonStyle())
                    Button {
                        model.removeHit(pick)
                        selected = nil
                    } label: {
                        Text("Remove").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(OutlineButtonStyle())
                    Button {
                        model.seek(toAudioSeconds: seconds)
                    } label: {
                        Text("Go to").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(OutlineButtonStyle())
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Playhead \(preciseTime(model.audioSeconds)). Tap a marker or tick to inspect and fix that hit; drag to move through the take.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                Menu {
                    ForEach(DrumInstrument.allCases) { instrument in
                        Button(instrument.label) { model.addHit(instrument) }
                    }
                } label: {
                    Text("Add hit at playhead").frame(maxWidth: .infinity, minHeight: 44)
                }
                .menuStyle(.button)
                .buttonStyle(OutlineButtonStyle())
            }
        }
        HStack(spacing: 12) {
            legend(Theme.redBright, "sound")
            legend(.white, "dot")
            HStack(spacing: 4) {
                Rectangle().stroke(Color.white, lineWidth: 1).frame(width: 4, height: 12).accessibilityHidden(true)
                Text("movement").font(.caption2).foregroundStyle(Theme.muted)
            }
            legend(Theme.ok, "your edit")
            Spacer()
            if !model.edits.isEmpty {
                Button("Undo \(model.edits.count) edit\(model.edits.count == 1 ? "" : "s")") { model.edits = HitEdits() }
                    .font(.caption.weight(.semibold))
                    .tint(Theme.redBright)
                    .frame(minHeight: 44)
            }
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Rectangle().fill(color).frame(width: 3, height: 12).accessibilityHidden(true)
            Text(text).font(.caption2).foregroundStyle(Theme.muted)
        }
    }

    private func preciseTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.000" }
        let whole = Int(seconds)
        return String(format: "%d:%02d.%03d", whole / 60, whole % 60, Int((seconds - Double(whole)) * 1000))
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved ("triggering timeline to reconcile", "see where it's
// triggering on the peaks"): new file — Hits tool with waveform + trigger markers, per-drum lanes, inspect/fix/add.
// 2026-11-28 — Claude (Claude Code), owner-approved: hollow ticks and inspector text for movement-fired hits.
// 2026-11-28 — Claude (Claude Code), owner-approved: inspector wording for dot-found strokes.
