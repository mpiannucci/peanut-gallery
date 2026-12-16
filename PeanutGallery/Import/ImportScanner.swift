import Foundation

/// One photo found on the card, possibly made of a RAW file and its companion JPEG.
struct ImportCandidate: Sendable, Equatable {
    let baseName: String
    let primaryURL: URL
    var pairedJpegURL: URL?
    let mediaKind: MediaKind
    var fileSizeBytes: Int64 = 0
    var fingerprint = ""
    var metadata = PhotoMetadata()
}

enum ImportScanner {
    /// Finds every supported photo in `urls`, descending into folders.
    static func enumerate(_ urls: [URL]) -> [URL] {
        var found: [URL] = []
        for url in urls {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if !isDirectory {
                if SupportedFormats.kind(of: url) != nil { found.append(url) }
                continue
            }
            let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            )
            while let file = enumerator?.nextObject() as? URL {
                guard SupportedFormats.kind(of: file) != nil,
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                else { continue }
                found.append(file)
            }
        }
        return found
    }

    /// Joins RAW and JPEG files that share a directory and a case-insensitive filename stem.
    static func pair(_ files: [URL]) -> [ImportCandidate] {
        var jpegsByStem: [String: URL] = [:]
        for file in files where SupportedFormats.kind(of: file) == .jpeg {
            let key = stemKey(file)
            if jpegsByStem[key] == nil { jpegsByStem[key] = file }
        }

        var pairedJpegs: Set<URL> = []
        var candidates: [ImportCandidate] = []
        for file in files where SupportedFormats.kind(of: file) == .raw {
            let jpeg = jpegsByStem.removeValue(forKey: stemKey(file))
            if let jpeg { pairedJpegs.insert(jpeg) }
            candidates.append(ImportCandidate(
                baseName: file.deletingPathExtension().lastPathComponent,
                primaryURL: file,
                pairedJpegURL: jpeg,
                mediaKind: jpeg == nil ? .raw : .rawPlusJpeg
            ))
        }
        for file in files where !pairedJpegs.contains(file) {
            let kind: MediaKind
            switch SupportedFormats.kind(of: file) {
            case .jpeg: kind = .jpeg
            case .heic: kind = .heic
            case .png: kind = .png
            case .raw, nil: continue
            }
            candidates.append(ImportCandidate(
                baseName: file.deletingPathExtension().lastPathComponent, primaryURL: file, mediaKind: kind
            ))
        }
        return candidates
    }

    /// Enumerates, pairs and reads metadata, returning candidates in capture order.
    @concurrent
    static func scan(
        _ urls: [URL],
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> [ImportCandidate] {
        let pending = pair(enumerate(urls))
        var results: [ImportCandidate] = []
        results.reserveCapacity(pending.count)
        progress(0, pending.count)

        // A few concurrent reads hide card latency without thrashing a slow reader.
        try await withThrowingTaskGroup(of: ImportCandidate.self) { group in
            var remaining = pending.makeIterator()
            for _ in 0..<4 {
                if let next = remaining.next() { group.addTask { inspect(next) } }
            }
            while let candidate = try await group.next() {
                try Task.checkCancellation()
                results.append(candidate)
                progress(results.count, pending.count)
                if let next = remaining.next() { group.addTask { inspect(next) } }
            }
        }
        return results.sorted(by: inCaptureOrder)
    }

    /// The fingerprint uses the primary file alone, so a RAW still matches whether or not its
    /// JPEG was selected alongside it.
    static func fingerprint(baseName: String, primarySize: Int64, captureStamp: String?, fileDate: Date?) -> String {
        let stamp = captureStamp ?? fileDate.map { "file:\(Int($0.timeIntervalSince1970))" } ?? "undated"
        return "\(baseName.lowercased())|\(primarySize)|\(stamp)"
    }

    static func inCaptureOrder(_ a: ImportCandidate, _ b: ImportCandidate) -> Bool {
        let dateA = a.metadata.capturedAt ?? .distantFuture
        let dateB = b.metadata.capturedAt ?? .distantFuture
        if dateA != dateB { return dateA < dateB }
        let order = a.baseName.localizedStandardCompare(b.baseName)
        if order != .orderedSame { return order == .orderedAscending }
        return a.primaryURL.path < b.primaryURL.path
    }

    private static func inspect(_ candidate: ImportCandidate) -> ImportCandidate {
        autoreleasepool {
            var candidate = candidate
            let values = try? candidate.primaryURL.resourceValues(
                forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey]
            )
            let primarySize = Int64(values?.fileSize ?? 0)
            let pairedSize = candidate.pairedJpegURL.flatMap {
                try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize
            } ?? 0
            candidate.metadata = PhotoMetadata(contentsOf: candidate.primaryURL)
            candidate.fileSizeBytes = primarySize + Int64(pairedSize)
            candidate.fingerprint = fingerprint(
                baseName: candidate.baseName,
                primarySize: primarySize,
                captureStamp: candidate.metadata.captureStamp,
                fileDate: values?.creationDate ?? values?.contentModificationDate
            )
            return candidate
        }
    }

    private static func stemKey(_ url: URL) -> String {
        url.deletingPathExtension().path.lowercased()
    }
}
