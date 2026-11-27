import Foundation

/// Settings for the whole-kit strip (milestone 1A): level, EQ, compression and reverb on the
/// preserved room-mic recording. Later milestones add sample strips/buses beside this strip;
/// this type deliberately describes only the original-kit strip.
public struct KitStripSettings: Codable, Equatable, Sendable {
    /// When true the render contains no effects and no level change, so the output equals the
    /// extracted original audio. Used to verify the pipeline itself and for A/B listening.
    public var processingBypassed: Bool = false

    /// Output level of the strip, in dB. Applied as an exact gain after the effect chain.
    public var levelDB: Float = 0

    public var eqEnabled: Bool = true
    public var eqBands: [EQBand] = EQBand.defaultBands

    public var compressorEnabled: Bool = true
    public var compressor = CompressorSettings()

    public var reverbEnabled: Bool = true
    public var reverb = ReverbSettings()

    public init() {}

    /// Copy with every value inside the range the underlying audio units accept.
    public func clamped() -> KitStripSettings {
        var s = self
        s.levelDB = s.levelDB.clamped(to: -24...12)
        s.eqBands = s.eqBands.map { $0.clamped() }
        s.compressor = s.compressor.clamped()
        s.reverb = s.reverb.clamped()
        return s
    }

    /// Linear gain for `levelDB`, or exactly 1 when processing is bypassed.
    public var outputGain: Float {
        processingBypassed ? 1 : Float(pow(10, Double(levelDB) / 20))
    }
}

public struct EQBand: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case lowShelf, parametric, highShelf }

    public var name: String
    public var kind: Kind
    public var frequency: Float          // Hz
    public var gainDB: Float             // dB
    public var bandwidthOctaves: Float   // parametric bands only
    public var enabled: Bool

    public init(name: String, kind: Kind, frequency: Float, gainDB: Float = 0,
                bandwidthOctaves: Float = 1, enabled: Bool = true) {
        self.name = name; self.kind = kind; self.frequency = frequency
        self.gainDB = gainDB; self.bandwidthOctaves = bandwidthOctaves; self.enabled = enabled
    }

    public static let defaultBands: [EQBand] = [
        EQBand(name: "Low", kind: .lowShelf, frequency: 100),
        EQBand(name: "Mid", kind: .parametric, frequency: 500, bandwidthOctaves: 1),
        EQBand(name: "High", kind: .highShelf, frequency: 8000)
    ]

    public func clamped() -> EQBand {
        var b = self
        b.frequency = b.frequency.clamped(to: 20...20000)
        b.gainDB = b.gainDB.clamped(to: -18...18)
        b.bandwidthOctaves = b.bandwidthOctaves.clamped(to: 0.1...4)
        return b
    }
}

/// Parameters for Apple's built-in dynamics processor audio unit.
public struct CompressorSettings: Codable, Equatable, Sendable {
    public var thresholdDB: Float = -18     // unit range -40...20
    public var headroomDB: Float = 5        // unit range 0.1...40; smaller = harder knee/higher ratio
    public var attackSeconds: Float = 0.003 // unit range 0.0001...0.2
    public var releaseSeconds: Float = 0.08 // unit range 0.01...3
    public var makeupGainDB: Float = 3      // unit range -40...40 (OverallGain)

    public init() {}

    public func clamped() -> CompressorSettings {
        var c = self
        c.thresholdDB = c.thresholdDB.clamped(to: -40...20)
        c.headroomDB = c.headroomDB.clamped(to: 0.1...40)
        c.attackSeconds = c.attackSeconds.clamped(to: 0.0001...0.2)
        c.releaseSeconds = c.releaseSeconds.clamped(to: 0.01...3)
        c.makeupGainDB = c.makeupGainDB.clamped(to: -40...40)
        return c
    }
}

public struct ReverbSettings: Codable, Equatable, Sendable {
    public enum Room: String, Codable, Sendable, CaseIterable {
        case smallRoom, mediumRoom, largeRoom, mediumHall, plate
        public var label: String {
            switch self {
            case .smallRoom: return "Small room"
            case .mediumRoom: return "Medium room"
            case .largeRoom: return "Large room"
            case .mediumHall: return "Hall"
            case .plate: return "Plate"
            }
        }
    }
    public var room: Room = .smallRoom
    /// Wet/dry mix in percent (0 = dry only).
    public var wetPercent: Float = 12

    public init() {}

    public func clamped() -> ReverbSettings {
        var r = self
        r.wetPercent = r.wetPercent.clamped(to: 0...100)
        return r
    }
}

/// Which audio the preview plays. Exactly one source is audible in each mode, which is how
/// the preview avoids doubling the original and its processed copy.
public enum ListenMode: String, Codable, Sendable, CaseIterable {
    case original, processed

    /// Volumes for the (original, processed) preview tracks.
    public var trackVolumes: (original: Float, processed: Float) {
        switch self {
        case .original: return (1, 0)
        case .processed: return (0, 1)
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
