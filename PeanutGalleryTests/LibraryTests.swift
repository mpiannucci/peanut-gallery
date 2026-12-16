import Foundation
import SwiftData
import Testing
@testable import PeanutGallery

@MainActor
struct LibraryTests {
    let env: TestEnvironment
    init() throws { env = try TestEnvironment() }

    private func session(_ count: Int) async throws -> ImportSession {
        for index in 1...count { try env.addFile("DSC_000\(index).NEF", bytes: index * 100) }
        return try await env.importCard()
    }

    @Test func purgeDeletesFilesAndRecalculatesStorage() async throws {
        try env.addFile("DSC_0003.JPG", bytes: 50)
        let session = try await session(3)
        let shots = session.shots.sorted { $0.baseName < $1.baseName }
        shots[0].status = .kept
        shots[2].status = .discarded
        #expect(session.metrics.reclaimableDiscardedBytes == 350)
        #expect(session.metrics.discardedFileCount == 2)

        let source = try #require(env.library.imageSource(for: shots[2]))
        try FileManager.default.createDirectory(
            at: source.thumbnailURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data([1]).write(to: source.thumbnailURL)

        #expect(try env.library.purgeDiscarded(in: session) == 350)
        #expect(env.filesOnDisk(session.id) == ["DSC_0001.NEF", "DSC_0002.NEF"])
        #expect(!FileManager.default.fileExists(atPath: source.thumbnailURL.path))
        #expect(session.metrics.totalBytesOnDisk == 300)
        #expect(session.metrics.discarded == 0)
        #expect(try env.context.fetchCount(FetchDescriptor<Shot>()) == 2)
    }

    @Test func deletingSessionRemovesFilesAndCascades() async throws {
        let session = try await session(2)
        let directory = env.storage.directory(for: session.id)
        try env.library.delete(session)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(try env.context.fetchCount(FetchDescriptor<Shot>()) == 0)
    }

    @Test func reconcileRemovesOnlyOrphans() async throws {
        let session = try await session(2)
        try Data([1]).write(to: env.storage.fileURL("DSC_0009.NEF.partial", in: session.id))
        let orphan = try env.storage.createSessionDirectory(UUID())
        env.library.reconcile()
        #expect(env.filesOnDisk(session.id) == ["DSC_0001.NEF", "DSC_0002.NEF"])
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test func metricsAndCoverFollowStatus() async throws {
        let session = try await session(3)
        let shots = session.sortedShots
        #expect(session.coverShot === shots[0])
        shots[1].status = .kept
        shots[2].status = .kept
        shots[2].exportedAt = .now
        #expect(session.coverShot === shots[1])
        #expect(session.metrics.kept == 2)
        #expect(session.metrics.unexportedKeptCount == 1)
    }
}
