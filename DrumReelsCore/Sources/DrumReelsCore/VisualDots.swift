import AVFoundation
import CoreVideo

// Visual trigger dots (hybrid with the audio triggers). The audio decides WHEN a hit happened
// (about 1 ms); a dot placed on a drum in the video helps decide WHICH drum it was, by how much the
// picture moved inside the dot around that moment. Video alone is never used for timing
// (frames are 17–33 ms apart).

/// A circle on the displayed picture. Coordinates are fractions of the displayed width/height
/// (0,0 = top left); the radius is a fraction of the displayed width.
public struct VisualZone: Codable, Equatable, Sendable, Identifiable {
    public var instrument: DrumInstrument
    public var x: Float
    public var y: Float
    public var radius: Float
    public var enabled: Bool
    /// Fire on movement alone: a clear strike in the dot triggers even with no sound (timing snaps to a
    /// sound within 40 ms when there is one, else video timing, about one frame).
    public var videoOnly: Bool
    /// Catch fast notes (hybrid): every stroke the dot sees is checked against the drum's own sound within
    /// 25 ms; a small sound bump there becomes a hit, even when it is too quiet or too close to the previous
    /// hit for the sound detector alone (fast fills, ghost notes). No bump, no hit.
    public var catchFastNotes: Bool

    public var id: DrumInstrument { instrument }

    public init(instrument: DrumInstrument, x: Float, y: Float, radius: Float = 0.08, enabled: Bool = true,
                videoOnly: Bool = false, catchFastNotes: Bool = false) {
        self.instrument = instrument
        self.x = x
        self.y = y
        self.radius = radius
        self.enabled = enabled
        self.videoOnly = videoOnly
        self.catchFastNotes = catchFastNotes
    }

    enum CodingKeys: String, CodingKey { case instrument, x, y, radius, enabled, videoOnly, catchFastNotes }

    /// Dots saved before `videoOnly` existed still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instrument = try c.decode(DrumInstrument.self, forKey: .instrument)
        x = try c.decode(Float.self, forKey: .x)
        y = try c.decode(Float.self, forKey: .y)
        radius = try c.decodeIfPresent(Float.self, forKey: .radius) ?? 0.08
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        videoOnly = try c.decodeIfPresent(Bool.self, forKey: .videoOnly) ?? false
        catchFastNotes = try c.decodeIfPresent(Bool.self, forKey: .catchFastNotes) ?? false
    }
}

public struct DotSettings: Codable, Equatable, Sendable {
    public var zones: [VisualZone] = []
    /// 0...100. Higher lets smaller movements in a dot count.
    public var sensitivity: Float = 50
    /// On: a clear dot overrides the sound match. Off: a dot only decides when the sound match is unsure.
    public var dotDecides = true
    /// 0...100. How small a sound the any-sound detector reacts to (it only triggers where a dot moved).
    public var anySoundSensitivity: Float = 50

    public init() {}

    enum CodingKeys: String, CodingKey { case zones, sensitivity, dotDecides, anySoundSensitivity }

    /// Settings saved by older versions (missing newer fields) still load, with defaults for what is missing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        zones = try c.decodeIfPresent([VisualZone].self, forKey: .zones) ?? []
        sensitivity = try c.decodeIfPresent(Float.self, forKey: .sensitivity) ?? 50
        dotDecides = try c.decodeIfPresent(Bool.self, forKey: .dotDecides) ?? true
        anySoundSensitivity = try c.decodeIfPresent(Float.self, forKey: .anySoundSensitivity) ?? 50
    }

    public func zone(for instrument: DrumInstrument) -> VisualZone? {
        zones.first { $0.instrument == instrument }
    }

    public mutating func setZone(_ zone: VisualZone) {
        if let i = zones.firstIndex(where: { $0.instrument == zone.instrument }) { zones[i] = zone } else { zones.append(zone) }
    }

    public mutating func removeZone(for instrument: DrumInstrument) {
        zones.removeAll { $0.instrument == instrument }
    }

    public var activeZones: [VisualZone] { zones.filter(\.enabled) }
}

/// A coarse grayscale copy of every video frame, in display orientation, for measuring movement
/// inside the dots. About 36 columns wide; one byte per cell.
public struct MotionGrid: Sendable {
    public let columns: Int
    public let rows: Int
    /// Presentation time of each frame on the asset timeline, in seconds.
    public let times: [Double]
    /// times.count × rows × columns, row-major per frame.
    let frames: [UInt8]

    public init(columns: Int, rows: Int, times: [Double], frames: [UInt8]) {
        self.columns = columns
        self.rows = rows
        self.times = times
        self.frames = frames
    }

    /// Displayed width / height of the video.
    public var displayAspect: Double { Double(columns) / Double(rows) }

    /// Decodes the video track once and keeps the coarse grid (sampled 4×4 points per cell).
    public static func read(videoURL: URL, columns: Int = 36) async throws -> MotionGrid {
        let asset = AVURLAsset(url: videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PipelineError.noVideoTrack }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let display = CGRect(origin: .zero, size: natural).applying(transform)
        let dw = abs(display.width), dh = abs(display.height)
        guard dw > 0, dh > 0 else { throw PipelineError.readerFailed("video size") }
        let rows = max(16, min(96, Int((Double(columns) * Double(dh / dw)).rounded())))
        let inverse = transform.inverted()

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw PipelineError.readerFailed(reader.error?.localizedDescription ?? "video reader") }

        var times: [Double] = []
        var frames: [UInt8] = []
        var offsets: [[Int]] = []   // per cell: byte offsets into the luma plane
        while let sample = output.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let raw = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { continue }
            let luma = raw.assumingMemoryBound(to: UInt8.self)
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
            let bw = CVPixelBufferGetWidthOfPlane(pixels, 0), bh = CVPixelBufferGetHeightOfPlane(pixels, 0)
            if offsets.isEmpty {
                let sx = Double(bw) / Double(natural.width), sy = Double(bh) / Double(natural.height)
                for j in 0..<rows {
                    for i in 0..<columns {
                        var cell: [Int] = []
                        for a in 0..<4 {
                            for b in 0..<4 {
                                let px = Double(display.minX) + (Double(i) + (Double(a) + 0.5) / 4) * Double(dw) / Double(columns)
                                let py = Double(display.minY) + (Double(j) + (Double(b) + 0.5) / 4) * Double(dh) / Double(rows)
                                let p = CGPoint(x: px, y: py).applying(inverse)
                                let bx = min(max(Int(Double(p.x) * sx), 0), bw - 1)
                                let by = min(max(Int(Double(p.y) * sy), 0), bh - 1)
                                cell.append(by * bytesPerRow + bx)
                            }
                        }
                        offsets.append(cell)
                    }
                }
            }
            for cell in offsets {
                var sum = 0
                for o in cell { sum += Int(luma[o]) }
                frames.append(UInt8(sum / cell.count))
            }
            times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        guard reader.status == .completed else { throw PipelineError.readerFailed(reader.error?.localizedDescription ?? "video read") }
        return MotionGrid(columns: columns, rows: rows, times: times, frames: frames)
    }

    /// Cells whose centres fall inside the zone (at least the nearest one).
    func cells(in zone: VisualZone) -> [Int] {
        let heightPerWidth = Float(rows) / Float(columns)   // display height in width units
        var inside: [Int] = []
        var nearest = 0
        var nearestDistance = Float.greatestFiniteMagnitude
        for j in 0..<rows {
            for i in 0..<columns {
                let u = (Float(i) + 0.5) / Float(columns), v = (Float(j) + 0.5) / Float(rows)
                let dx = u - zone.x, dy = (v - zone.y) * heightPerWidth
                let d = (dx * dx + dy * dy).squareRoot()
                if d <= zone.radius { inside.append(j * columns + i) }
                if d < nearestDistance { nearestDistance = d; nearest = j * columns + i }
            }
        }
        return inside.isEmpty ? [nearest] : inside
    }

    /// Mean absolute change inside the zone from the previous frame, per frame (frame 0 = 0).
    public func motion(in zone: VisualZone) -> [Float] {
        let cellCount = columns * rows
        let count = times.count
        guard count > 1, frames.count == count * cellCount else { return [Float](repeating: 0, count: count) }
        let cells = self.cells(in: zone)
        var out = [Float](repeating: 0, count: count)
        for f in 1..<count {
            var sum = 0
            let a = f * cellCount, b = (f - 1) * cellCount
            for c in cells { sum += abs(Int(frames[a + c]) - Int(frames[b + c])) }
            out[f] = Float(sum) / Float(cells.count)
        }
        return out
    }
}

/// The dots' movement, ready to vote on audio hits.
public struct DotEvidence: Sendable {
    struct Zone: Sendable {
        let instrument: DrumInstrument
        let motion: [Float]
        let typical: Float
        let videoOnly: Bool
        let catchFastNotes: Bool
    }

    let times: [Double]
    let zones: [Zone]
    let audioStartSeconds: Double
    let threshold: Float
    public let decides: Bool
    public let anySoundSensitivity: Float

    public init(grid: MotionGrid, settings: DotSettings, audioStartSeconds: Double) {
        times = grid.times
        zones = settings.activeZones.map { zone in
            let motion = grid.motion(in: zone)
            let sorted = motion.sorted()
            let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            return Zone(instrument: zone.instrument, motion: motion, typical: max(median, 0.5), videoOnly: zone.videoOnly,
                        catchFastNotes: zone.catchFastNotes)
        }
        self.audioStartSeconds = audioStartSeconds
        // Sensitivity 0 → movement must be 6× the dot's usual; 100 → 1.5×.
        threshold = 6 - 4.5 * min(max(settings.sensitivity / 100, 0), 1)
        decides = settings.dotDecides
        anySoundSensitivity = settings.anySoundSensitivity
    }

    public var instruments: [DrumInstrument] { zones.map(\.instrument) }

    /// Strikes seen by dots set to "fire on movement alone" or "catch fast notes": (drum, audio-file seconds,
    /// strength 0...1, whether movement alone may fire without sound). A strike is a local peak of the dot's
    /// movement at least `threshold` × its usual movement, at most one per 45 ms; its time is the middle of
    /// the two frames that changed.
    public func movementStrikes() -> [(instrument: DrumInstrument, audioSeconds: Double, strength: Float, videoOnly: Bool)] {
        var out: [(instrument: DrumInstrument, audioSeconds: Double, strength: Float, videoOnly: Bool)] = []
        for zone in zones where zone.videoOnly || zone.catchFastNotes {
            let m = zone.motion
            guard m.count > 2, m.count == times.count else { continue }
            var last = -Double.infinity
            for f in 1..<(m.count - 1) {
                let ratio = m[f] / zone.typical
                guard ratio >= threshold, m[f] >= m[f - 1], m[f] > m[f + 1] else { continue }
                let t = (times[f] + times[f - 1]) / 2
                guard t - last >= 0.045 else { continue }
                last = t
                out.append((zone.instrument, t - audioStartSeconds, min(1, max(0.3, ratio / (threshold * 3))), zone.videoOnly))
            }
        }
        return out
    }
    public var isEmpty: Bool { zones.isEmpty }

    /// The dot that moved clearly around a hit at `audioSeconds` (audio-file time), if any: the strongest
    /// movement from 70 ms before to 20 ms after, relative to the dot's usual movement. It must pass the
    /// threshold and be at least 1.3× the next dot's.
    public func vote(atAudioSeconds audioSeconds: Double, among candidates: [DrumInstrument]) -> DrumInstrument? {
        let t = audioStartSeconds + audioSeconds
        guard !times.isEmpty else { return nil }
        var lo = 0, hi = times.count
        while lo < hi { let mid = (lo + hi) / 2; if times[mid] < t - 0.07 { lo = mid + 1 } else { hi = mid } }
        var best: (DrumInstrument, Float)?
        var second: Float = 0
        for zone in zones where candidates.contains(zone.instrument) {
            var peak: Float = 0
            var f = lo
            while f < times.count, times[f] <= t + 0.02 {
                if f < zone.motion.count { peak = max(peak, zone.motion[f]) }
                f += 1
            }
            let ratio = peak / zone.typical
            if let b = best {
                if ratio > b.1 { second = b.1; best = (zone.instrument, ratio) } else { second = max(second, ratio) }
            } else {
                best = (zone.instrument, ratio)
            }
        }
        guard let b = best, b.1 >= threshold, b.1 >= 1.3 * second else { return nil }
        return b.0
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved ("a hybrid of the triggering system plus the dot"):
// new file — visual dots, display-oriented motion grid from the video, and dot voting on audio hits.
// 2026-11-28 — Claude (Claude Code), owner-approved: any-sound sensitivity for the dot-only detector.
// 2026-11-28 — Claude (Claude Code), owner-approved ("fire for movement on its own"): VisualZone.videoOnly
// (backward-compatible decoding) and movementStrikes().
// 2026-11-28 — Claude (Claude Code), owner-approved: DotSettings loads saves from older versions (cloud run #15
// showed v0.9/v0.10 dots would have been dropped after updating).
// 2026-11-28 — Claude (Claude Code), owner-approved ("hybrid ... fast 16th notes"): catchFastNotes per dot;
// strikes for both modes, at most one per 45 ms.
