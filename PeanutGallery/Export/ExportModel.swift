import Foundation
import SwiftData
import UIKit

@MainActor
@Observable
final class ExportModel {
    enum Phase {
        case options
        case working(completed: Int, total: Int)
        case sharing([URL])
        case finished(exported: Int, failures: [String], cancelled: Bool)
        case accessDenied
    }

    let shots: [Shot]
    let containsRaw: Bool
    let containsPairs: Bool
    let containsEdits: Bool
    var format = ExportFormat.jpeg
    var preferCameraJpeg = false
    private(set) var phase = Phase.options

    @ObservationIgnored private let library: PhotoLibrary
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var shareDirectory: URL?
    @ObservationIgnored private var sharedShots: [Shot] = []
    @ObservationIgnored private var failures: [String] = []

    init(shots: [Shot], library: PhotoLibrary) {
        self.shots = shots
        self.library = library
        containsRaw = shots.contains { $0.mediaKind.isRaw }
        containsPairs = shots.contains { $0.mediaKind == .rawPlusJpeg && $0.editRecipeData == nil }
        containsEdits = shots.contains { $0.editRecipeData != nil }
    }

    var isWorking: Bool {
        if case .working = phase { true } else { false }
    }

    func saveToCameraRoll() {
        start { [self] directory in
            guard await PhotoExporter.requestPhotosAccess() else {
                phase = .accessDenied
                return
            }
            var exported = 0
            await forEachShot(in: directory) { shot, files, stem in
                try await PhotoExporter.saveToPhotos(files, stem: stem)
                shot.exportedAt = .now
                exported += 1
                // Rendered JPEGs are large, so release each as soon as Photos has its copy.
                let rendered = directory.appending(path: "\(stem).jpg")
                try? FileManager.default.removeItem(at: rendered)
            }
            try? library.context.save()
            phase = .finished(exported: exported, failures: failures, cancelled: Task.isCancelled)
        }
    }

    func share() {
        start(keepsDirectory: true) { [self] directory in
            var urls: [URL] = []
            sharedShots = []
            await forEachShot(in: directory) { shot, files, _ in
                urls += files.all
                sharedShots.append(shot)
            }
            if Task.isCancelled || urls.isEmpty {
                cleanUpShare()
                phase = .finished(exported: 0, failures: failures, cancelled: Task.isCancelled)
            } else {
                phase = .sharing(urls)
            }
        }
    }

    func shareEnded(completed: Bool) {
        guard case .sharing = phase else { return }
        if completed {
            sharedShots.forEach { $0.exportedAt = .now }
            try? library.context.save()
            phase = .finished(exported: sharedShots.count, failures: failures, cancelled: false)
        } else {
            phase = .options
        }
        cleanUpShare()
    }

    func cancel() { task?.cancel() }

    private func cleanUpShare() {
        if let shareDirectory { try? FileManager.default.removeItem(at: shareDirectory) }
        shareDirectory = nil
        sharedShots = []
    }

    private func start(keepsDirectory: Bool = false, _ work: @escaping @MainActor (URL) async -> Void) {
        guard !isWorking else { return }
        failures = []
        phase = .working(completed: 0, total: shots.count)
        task = Task {
            let activity = LongRunningActivity(name: "Export photos")
            defer { activity.end() }
            do {
                let directory = try PhotoExporter.makeTemporaryDirectory()
                if keepsDirectory { shareDirectory = directory }
                await work(directory)
                if !keepsDirectory { try? FileManager.default.removeItem(at: directory) }
            } catch {
                phase = .finished(exported: 0, failures: [error.localizedDescription], cancelled: false)
            }
        }
    }

    private func forEachShot(
        in directory: URL, _ body: @MainActor (Shot, ExportFiles, String) async throws -> Void
    ) async {
        var namer = UniqueNamer()
        for (index, shot) in shots.enumerated() {
            if Task.isCancelled { return }
            let stem = namer.uniqueStem(for: shot.baseName)
            do {
                guard let source = library.imageSource(for: shot) else { continue }
                let files = try await PhotoExporter.prepare(
                    ExportItem(source: source, baseName: shot.baseName),
                    format: format, preferCameraJpeg: preferCameraJpeg, stem: stem, in: directory
                )
                try await body(shot, files, stem)
            } catch {
                failures.append("\(shot.baseName): \(error.localizedDescription)")
            }
            phase = .working(completed: index + 1, total: shots.count)
        }
    }
}

/// Keeps the screen awake, and asks for a little background time, during long file work.
@MainActor
final class LongRunningActivity {
    private static var activeCount = 0
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var hasEnded = false

    init(name: String) {
        Self.activeCount += 1
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    func end() {
        guard !hasEnded else { return }
        hasEnded = true
        Self.activeCount -= 1
        UIApplication.shared.isIdleTimerDisabled = Self.activeCount > 0
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
