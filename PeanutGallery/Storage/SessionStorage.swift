import Foundation

/// Owns the on-disk layout of staged photos. Everything lives beneath one root that is
/// excluded from device backups, so staged RAW files never reach iCloud.
struct SessionStorage: Sendable {
    let root: URL
    let thumbnailsRoot: URL

    var sessionsRoot: URL { root.appending(path: "Sessions", directoryHint: .isDirectory) }
    var databaseURL: URL { root.appending(path: "Library.store") }

    static let live = SessionStorage(
        root: URL.applicationSupportDirectory.appending(path: "PeanutGallery", directoryHint: .isDirectory),
        thumbnailsRoot: URL.cachesDirectory.appending(path: "PeanutGallery/Thumbnails", directoryHint: .isDirectory)
    )

    /// Creates the root directories. The database shares the excluded root because restoring
    /// its records without the photo files would only produce broken sessions.
    func prepare() throws {
        try createExcludedDirectory(root)
        try createExcludedDirectory(sessionsRoot)
    }

    func directory(for sessionID: UUID) -> URL {
        sessionsRoot.appending(path: sessionID.uuidString, directoryHint: .isDirectory)
    }

    func fileURL(_ name: String, in sessionID: UUID) -> URL {
        directory(for: sessionID).appending(path: name, directoryHint: .notDirectory)
    }

    func thumbnailDirectory(for sessionID: UUID) -> URL {
        thumbnailsRoot.appending(path: sessionID.uuidString, directoryHint: .isDirectory)
    }

    func thumbnailURL(for shotID: UUID, in sessionID: UUID) -> URL {
        thumbnailDirectory(for: sessionID).appending(path: "\(shotID.uuidString).jpg", directoryHint: .notDirectory)
    }

    @discardableResult
    func createSessionDirectory(_ sessionID: UUID) throws -> URL {
        try prepare()
        let url = directory(for: sessionID)
        try createExcludedDirectory(url)
        return url
    }

    func deleteSession(_ sessionID: UUID) throws {
        try? FileManager.default.removeItem(at: thumbnailDirectory(for: sessionID))
        try removeIfPresent(directory(for: sessionID))
    }

    func deleteFiles(_ names: [String], shotID: UUID, in sessionID: UUID) throws {
        try? FileManager.default.removeItem(at: thumbnailURL(for: shotID, in: sessionID))
        for name in names {
            try removeIfPresent(fileURL(name, in: sessionID))
        }
    }

    /// Deletes files that no database record refers to, such as those left by a crash
    /// partway through an import or a purge.
    func removeOrphans(keeping referenced: [UUID: Set<String>]) {
        let fileManager = FileManager.default
        for name in (try? fileManager.contentsOfDirectory(atPath: sessionsRoot.path)) ?? [] {
            guard let sessionID = UUID(uuidString: name) else { continue }
            guard let expected = referenced[sessionID] else {
                try? deleteSession(sessionID)
                continue
            }
            let directory = directory(for: sessionID)
            for file in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
            where !expected.contains(file) {
                try? fileManager.removeItem(at: directory.appending(path: file))
            }
        }
    }

    var availableBytes: Int64? {
        let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private func createExcludedDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Already gone, which is the outcome we wanted.
        }
    }
}
