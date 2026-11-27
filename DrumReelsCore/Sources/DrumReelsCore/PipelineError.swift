import Foundation

public enum PipelineError: LocalizedError, Equatable {
    case noVideoTrack
    case noAudioTrack
    case unsupportedAudioFormat(String)
    case readerFailed(String)
    case renderFailed(String)
    case writerFailed(String)
    case originalChanged
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "This file has no video track."
        case .noAudioTrack: return "This video has no embedded audio to process."
        case .unsupportedAudioFormat(let d): return "Unsupported audio format: \(d)"
        case .readerFailed(let d): return "Could not read the media: \(d)"
        case .renderFailed(let d): return "Audio processing failed: \(d)"
        case .writerFailed(let d): return "Export failed: \(d)"
        case .originalChanged: return "The preserved original no longer matches its recorded SHA-256."
        case .cancelled: return "Cancelled."
        }
    }
}
