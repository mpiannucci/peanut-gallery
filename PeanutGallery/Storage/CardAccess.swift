import Foundation

/// Finds the card folder for sessions whose photos are reviewed in place.
@MainActor
@Observable
final class CardAccess {
    private var folders: [UUID: URL] = [:]

    /// Nothing exists here, so a photo on a missing card simply can't be opened.
    private static let missing = URL(filePath: "/card-not-connected", directoryHint: .isDirectory)

    func folder(for session: ImportSession) -> URL { folders[session.id] ?? Self.missing }

    func isConnected(_ session: ImportSession) -> Bool { folders[session.id] != nil }

    /// Looks for the card again. Runs in the background, as a missing volume can be slow to answer.
    func refresh(_ session: ImportSession) async {
        guard let bookmark = session.cardBookmark else { return }
        let id = session.id
        if let folder = folders[id] {
            if await Self.isReachable(folder) { return }
            forget(id)
        }
        guard let folder = await Self.resolve(bookmark) else { return }
        // A second refresh may have finished first.
        if folders[id] == nil { folders[id] = folder } else { folder.stopAccessingSecurityScopedResource() }
    }

    /// Points a session at its card again. Returns `false` if the folder holds none of its photos.
    func reconnect(_ session: ImportSession, to url: URL) throws -> Bool {
        let hasAccess = url.startAccessingSecurityScopedResource()
        let matches = session.shots.lazy.filter(\.isOnCard).prefix(50).contains { shot in
            FileManager.default.fileExists(
                atPath: url.appending(path: shot.cardDirectory ?? "").appending(path: shot.primaryFileName).path
            )
        }
        do {
            guard matches else {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
                return false
            }
            session.cardBookmark = try url.bookmarkData()
        } catch {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
            throw error
        }
        forget(session.id)
        folders[session.id] = url
        return true
    }

    func forget(_ sessionID: UUID) {
        folders.removeValue(forKey: sessionID)?.stopAccessingSecurityScopedResource()
    }

    @concurrent
    private static func isReachable(_ url: URL) async -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @concurrent
    private static func resolve(_ bookmark: Data) async -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale) else { return nil }
        let hasAccess = url.startAccessingSecurityScopedResource()
        if FileManager.default.fileExists(atPath: url.path) { return url }
        if hasAccess { url.stopAccessingSecurityScopedResource() }
        return nil
    }
}
