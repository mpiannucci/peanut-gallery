import Foundation
import UniformTypeIdentifiers

enum SupportedFormats {
    enum FileKind: Sendable {
        case raw, jpeg, heic, png
    }

    private static let rawExtensions: Set<String> = [
        "nef", "nrw", "arw", "cr2", "cr3", "raf", "orf", "rw2", "dng", "pef", "srw",
    ]

    /// Returns `nil` for hidden files (including macOS `._` sidecars) and anything that isn't a photo.
    static func kind(of url: URL) -> FileKind? {
        guard !url.lastPathComponent.hasPrefix(".") else { return nil }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg": return .jpeg
        case "heic", "heif": return .heic
        case "png": return .png
        case "": return nil
        default:
            let isRaw = rawExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .rawImage) == true
            return isRaw ? .raw : nil
        }
    }
}
