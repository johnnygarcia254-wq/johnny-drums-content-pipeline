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
