import Foundation
import CryptoKit

/// What was imported, recorded at import time so preservation can be checked later.
public struct SourceRecord: Codable, Equatable, Sendable {
    public let id: UUID
    public let originalFilename: String
    public let storedFilename: String
    public let sha256: String
    public let byteCount: Int64
    public let importedAt: Date
}

/// One imported take. The original lives in `original/` and is never written after import;
/// every derived file (extracted audio, renders, exports) goes in `work/` or `exports/`.
public struct ImportedProject: Sendable {
    public let directory: URL
    public let record: SourceRecord

    public var originalURL: URL { directory.appendingPathComponent("original").appendingPathComponent(record.storedFilename) }
    public var workDirectory: URL { directory.appendingPathComponent("work") }
    public var exportsDirectory: URL { directory.appendingPathComponent("exports") }
    public var extractedAudioURL: URL { workDirectory.appendingPathComponent("extracted-original.caf") }

    /// Two alternating render files, so a new render never replaces the file the player is using.
    public func renderURL(slot: Int) -> URL { workDirectory.appendingPathComponent("render-\(slot % 2).caf") }

    /// A new export path that never replaces an earlier export.
    public func nextExportURL(fileExtension: String = "mp4") -> URL {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var url = exportsDirectory.appendingPathComponent("DrumReel-\(stamp).\(fileExtension)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = exportsDirectory.appendingPathComponent("DrumReel-\(stamp)-\(n).\(fileExtension)")
            n += 1
        }
        return url
    }
}

public final class ProjectStore {
    public let root: URL
    private let fm = FileManager.default

    public init(root: URL) { self.root = root }

    /// Application Support/DrumReels/Projects on device.
    public static func defaultStore() throws -> ProjectStore {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return ProjectStore(root: base.appendingPathComponent("DrumReels/Projects", isDirectory: true))
    }

    /// Copies `sourceURL` into a new project folder, hashes the copy, marks it read-only and
    /// confirms the copy's hash equals the source's. The caller's file is only read.
    public func importOriginal(from sourceURL: URL) throws -> ImportedProject {
        let id = UUID()
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let originalDir = dir.appendingPathComponent("original", isDirectory: true)
        try fm.createDirectory(at: originalDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("work"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("exports"), withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.isEmpty ? "mov" : sourceURL.pathExtension
        let storedName = "source.\(ext)"
        let dest = originalDir.appendingPathComponent(storedName)
        let sourceHash = try Self.sha256(of: sourceURL)
        try fm.copyItem(at: sourceURL, to: dest)
        let copyHash = try Self.sha256(of: dest)
        guard copyHash == sourceHash else { throw PipelineError.originalChanged }
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dest.path)

        let size = (try fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
        let record = SourceRecord(id: id, originalFilename: sourceURL.lastPathComponent, storedFilename: storedName,
                                  sha256: copyHash, byteCount: size, importedAt: Date())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(to: dir.appendingPathComponent("source.json"), options: .atomic)
        return ImportedProject(directory: dir, record: record)
    }

    /// True when the preserved original still has its import-time SHA-256.
    public func verifyOriginal(_ project: ImportedProject) throws -> Bool {
        try Self.sha256(of: project.originalURL) == project.record.sha256
    }

    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
