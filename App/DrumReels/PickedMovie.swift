import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

/// A movie received from the Photos picker. The picker hands over a temporary file that is
/// only valid inside the import closure, so it is copied out immediately; ProjectStore then
/// makes the preserved, hashed copy. The Photos library item itself is only read.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("picked-\(UUID().uuidString)")
                .appendingPathExtension(ext)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}
