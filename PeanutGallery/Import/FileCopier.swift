import Foundation

enum FileCopier {
    struct TruncatedCopy: Error {}

    static let partialSuffix = ".partial"

    /// Copies through a temporary `.partial` file and renames it once complete, so a file with
    /// its final name is always whole. Returns the number of bytes written.
    @concurrent
    static func copy(_ source: URL, to destination: URL) async throws -> Int64 {
        let partial = destination.appendingPathExtension(String(partialSuffix.dropFirst()))
        do {
            let written = try stream(source, to: partial)
            try FileManager.default.moveItem(at: partial, to: destination)
            return written
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    private static func stream(_ source: URL, to partial: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        try Data().write(to: partial)
        let writer = try FileHandle(forWritingTo: partial)
        defer { try? writer.close() }

        var written: Int64 = 0
        var reachedEnd = false
        while !reachedEnd {
            try Task.checkCancellation()
            try autoreleasepool {
                if let chunk = try reader.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                    try writer.write(contentsOf: chunk)
                    written += Int64(chunk.count)
                } else {
                    reachedEnd = true
                }
            }
        }
        if let expected = (attributes[.size] as? NSNumber)?.int64Value, expected != written {
            throw TruncatedCopy()
        }
        if let modified = attributes[.modificationDate] as? Date {
            try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: partial.path)
        }
        return written
    }
}

/// Hands out filenames that never collide. Cards routinely repeat names across folders
/// (`100NIKON/DSC_0001`, `101NIKON/DSC_0001`), and APFS volumes may ignore case.
struct UniqueNamer {
    private var usedStems: Set<String>

    init(existing stems: [String] = []) { usedStems = Set(stems.map { $0.lowercased() }) }

    mutating func uniqueStem(for stem: String) -> String {
        var candidate = stem
        var suffix = 2
        while !usedStems.insert(candidate.lowercased()).inserted {
            candidate = "\(stem)-\(suffix)"
            suffix += 1
        }
        return candidate
    }
}
