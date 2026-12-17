import Foundation
import SwiftData
import UIKit

/// How space is being used. Contains only totals, so it is safe to share with feedback.
struct StorageReport: Sendable {
    var sessions = 0
    var photos = 0
    var onCard = 0
    var keptBytes: Int64 = 0
    var unreviewedBytes: Int64 = 0
    var maybeBytes: Int64 = 0
    var discardedBytes: Int64 = 0
    var previewBytes: Int64 = 0
    var availableBytes: Int64?

    @MainActor
    static func make(for library: PhotoLibrary) async -> StorageReport {
        var report = StorageReport()
        for session in (try? library.context.fetch(FetchDescriptor<ImportSession>())) ?? [] {
            report.sessions += 1
            for shot in session.shots {
                report.photos += 1
                if shot.isOnCard {
                    report.onCard += 1
                    continue
                }
                switch shot.status {
                case .kept: report.keptBytes += shot.fileSizeBytes
                case .maybe: report.maybeBytes += shot.fileSizeBytes
                case .unreviewed: report.unreviewedBytes += shot.fileSizeBytes
                case .discarded: report.discardedBytes += shot.fileSizeBytes
                }
            }
        }
        report.availableBytes = library.storage.availableBytes
        report.previewBytes = await size(of: library.storage.thumbnailsRoot)
        return report
    }

    @concurrent
    private static func size(of directory: URL) async -> Int64 {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    @MainActor
    var diagnostics: String {
        """
        Peanut Gallery \(Self.appVersion)
        \(UIDevice.current.systemName) \(UIDevice.current.systemVersion), \(Self.hardware)
        Sessions: \(sessions), photos: \(photos), on card: \(onCard)
        Kept: \(keptBytes.formattedBytes)
        Unreviewed: \(unreviewedBytes.formattedBytes)
        Discarded: \(discardedBytes.formattedBytes)
        Previews: \(previewBytes.formattedBytes)
        Free: \(availableBytes?.formattedBytes ?? "unknown")
        """
    }

    /// Such as `iPhone19,1`.
    private static var hardware: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
