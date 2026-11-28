import SwiftUI
import AVFoundation
import DrumReelsCore

/// Plain video surface (no system controls), so the app's own transport and timeline drive playback.
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Visual trigger dots drawn over the video. Each dot shows its drum and hit count, flashes when a hit
/// of its drum plays, and can be dragged anywhere. While a dot is being placed, a tap puts it there.
struct DotsOverlay: View {
    @Environment(ProjectModel.self) private var model
    /// Live position of a dot being dragged (committed to the model when the drag ends).
    @State private var dragging: [DrumInstrument: CGPoint] = [:]

    var body: some View {
        GeometryReader { geo in
            let rect = videoRect(in: geo.size)
            let counts = Dictionary(grouping: model.hits, by: \.instrument).mapValues(\.count)
            ZStack(alignment: .top) {
                // Flash layer (redrawn with playback; does not take touches).
                TimelineView(.periodic(from: .now, by: 0.05)) { _ in
                    let audioSeconds = model.audioSeconds
                    ZStack(alignment: .topLeading) {
                        ForEach(model.dots.zones) { zone in
                            let size = CGFloat(zone.radius) * 2 * rect.width
                            let lit = zone.enabled && model.hasHit(zone.instrument, nearAudioSeconds: audioSeconds)
                            Circle()
                                .fill(dotColor(zone.instrument).opacity(lit ? 0.55 : 0))
                                .frame(width: size, height: size)
                                .position(position(of: zone, in: rect))
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .allowsHitTesting(false)

                // Rings, labels and drag handles.
                ZStack(alignment: .topLeading) {
                    ForEach(model.dots.zones) { zone in
                        let size = max(CGFloat(zone.radius) * 2 * rect.width, 44)
                        let ring = CGFloat(zone.radius) * 2 * rect.width
                        let color = dotColor(zone.instrument)
                        ZStack {
                            Circle()
                                .stroke(color.opacity(zone.enabled ? 1 : 0.35),
                                        style: StrokeStyle(lineWidth: 2, dash: zone.enabled ? [] : [4, 4]))
                                .frame(width: ring, height: ring)
                            Text("\(zone.instrument.label) · \(counts[zone.instrument] ?? 0)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(color)
                                .padding(.horizontal, 4)
                                .background(Theme.ground.opacity(0.6), in: Capsule())
                                .offset(y: ring / 2 + 10)
                                .fixedSize()
                        }
                        .frame(width: size, height: size)
                        .contentShape(Circle())
                        .position(position(of: zone, in: rect))
                        .gesture(
                            DragGesture(minimumDistance: 2, coordinateSpace: .named("dots"))
                                .onChanged { value in dragging[zone.instrument] = value.location }
                                .onEnded { value in
                                    dragging[zone.instrument] = nil
                                    guard rect.width > 0, rect.height > 0 else { return }
                                    model.moveDot(zone.instrument,
                                                  x: Float((value.location.x - rect.minX) / rect.width),
                                                  y: Float((value.location.y - rect.minY) / rect.height))
                                }
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(zone.instrument.label) dot, \(counts[zone.instrument] ?? 0) hits. Drag to move.")
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .allowsHitTesting(model.placingDot == nil)

                if let instrument = model.placingDot {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { point in
                            guard rect.contains(point) else { return }
                            model.placeDot(x: Float((point.x - rect.minX) / rect.width),
                                           y: Float((point.y - rect.minY) / rect.height))
                        }
                        .accessibilityLabel("Tap on the \(instrument.label.lowercased()) to place its dot")
                    Text("Tap where the \(instrument.label.lowercased()) is hit")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.ground.opacity(0.85), in: Capsule())
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "dots")
        }
    }

    private func position(of zone: VisualZone, in rect: CGRect) -> CGPoint {
        if let p = dragging[zone.instrument] { return p }
        return CGPoint(x: rect.minX + CGFloat(zone.x) * rect.width, y: rect.minY + CGFloat(zone.y) * rect.height)
    }

    /// Where the video sits inside the view (aspect fit, centred).
    private func videoRect(in size: CGSize) -> CGRect {
        let aspect = CGFloat(model.videoAspect ?? 9.0 / 16.0)
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        var w = size.width, h = size.width / aspect
        if h > size.height { h = size.height; w = h * aspect }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}

/// Dot colours: kick bone, snare bright red, hi-hat white (purple stays for the original audio).
func dotColor(_ instrument: DrumInstrument) -> Color {
    switch instrument.group {
    case .kickSnare: return instrument == .kick ? Theme.muted : Theme.redBright
    case .toms: return Theme.redBright
    case .cymbals: return .white
    }
}

func clockString(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let whole = Int(seconds)
    return String(format: "%d:%02d", whole / 60, whole % 60)
}

/// Time, play/pause and back-to-start. Polls the player a few times a second.
struct TransportBar: View {
    let player: AVPlayer
    let enabled: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let now = player.currentTime().seconds
            let total = player.currentItem?.duration.seconds ?? 0
            let playing = player.rate != 0
            HStack {
                Text("\(clockString(now)) / \(clockString(total))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .frame(width: 110, alignment: .leading)
                Spacer()
                Button {
                    if playing { player.pause() } else { player.play() }
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .accessibilityLabel(playing ? "Pause" : "Play")
                Spacer()
                Button {
                    player.seek(to: .zero)
                } label: {
                    Image(systemName: "backward.end.fill")
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .accessibilityLabel("Back to start")
                .frame(width: 110, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
        }
    }
}

/// Three lanes (video, original audio in purple, processed audio in red) with a white playhead.
/// Drag or tap anywhere on it to move through the take. The lanes are plain bars, not waveforms.
/// One detected hit, as a position along the take (0...1).
struct HitMark {
    let fraction: Double
    /// Kick and toms: lower half of the lane. Snare and cymbals: upper half.
    let isLow: Bool
}

struct TimelineStrip: View {
    let player: AVPlayer
    let hasTake: Bool
    let listenMode: ListenMode
    var marks: [HitMark] = []

    private let inset: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let total = player.currentItem?.duration.seconds ?? 0
                let now = player.currentTime().seconds
                let progress = (total.isFinite && total > 0 && now.isFinite) ? min(max(now / total, 0), 1) : 0
                let usable = max(geo.size.width - inset * 2, 1)
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 6) {
                        lane(hasTake ? Theme.surface : Theme.line, height: 30)
                        lane(hasTake ? Theme.purple.opacity(listenMode == .original ? 0.9 : 0.4) : Theme.line, height: 14)
                        lane(hasTake ? Theme.redBright.opacity(listenMode == .processed ? 0.9 : 0.4) : Theme.line, height: 14)
                            .overlay {
                                if !marks.isEmpty {
                                    // Trigger hits: kick/toms in the lower half, snare/cymbals in the upper half.
                                    Canvas { context, size in
                                        for mark in marks {
                                            let x = CGFloat(mark.fraction) * size.width
                                            let rect = CGRect(x: x, y: mark.isLow ? size.height / 2 : 0,
                                                              width: 1.5, height: size.height / 2)
                                            context.fill(Path(rect), with: .color(.white.opacity(0.9)))
                                        }
                                    }
                                }
                            }
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, inset)
                    if hasTake {
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: 2, height: geo.size.height)
                            .offset(x: inset + CGFloat(progress) * usable - 1)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { drag in
                        guard hasTake, total.isFinite, total > 0 else { return }
                        let fraction = min(max((drag.location.x - inset) / usable, 0), 1)
                        let target = CMTime(seconds: Double(fraction) * total, preferredTimescale: 600)
                        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Timeline")
                .accessibilityValue("\(clockString(now)) of \(clockString(total))")
            }
        }
        .frame(height: 96)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func lane(_ color: Color, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(color).frame(height: height)
    }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: new file for the CapCut-style layout
// (own video surface, transport bar and seekable timeline).
// 2026-11-28 — Claude (Claude Code), owner-approved: timeline shows trigger hit ticks (1B).
// 2026-11-28 — Claude (Claude Code), owner-approved: DotsOverlay (visual trigger dots over the video, tap to place).
// 2026-11-28 — Claude (Claude Code), owner-approved: shared dotColor (kick dot added).
// 2026-11-28 — Claude (Claude Code), owner-approved: dots are draggable and show hit counts; colours by drum group.
