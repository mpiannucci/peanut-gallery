import Foundation
import Testing
@testable import PeanutGallery

@MainActor
struct ImportTests {
    let env: TestEnvironment
    init() throws { env = try TestEnvironment() }

    // MARK: Pairing

    @Test func pairsRawAndJpegIgnoringCase() throws {
        let files = ["DSC_0042.NEF", "dsc_0042.jpg", "DSC_0043.nef", "DSC_0044.JPG"].map { env.card.appending(path: $0) }
        let shots = ImportScanner.pair(files).sorted { $0.baseName < $1.baseName }
        #expect(shots.map(\.mediaKind) == [.rawPlusJpeg, .raw, .jpeg])
        #expect(shots[0].primaryURL.lastPathComponent == "DSC_0042.NEF")
        #expect(shots[0].pairedJpegURL?.lastPathComponent == "dsc_0042.jpg")
    }

    @Test func doesNotPairAcrossDirectories() {
        let root = env.card.deletingLastPathComponent()
        let shots = ImportScanner.pair([
            root.appending(path: "100NIKON/DSC_0001.NEF"), root.appending(path: "101NIKON/DSC_0001.JPG"),
        ])
        #expect(shots.count == 2)
        #expect(shots.allSatisfy { $0.pairedJpegURL == nil })
    }

    @Test func enumerationRecursesAndSkipsHiddenAndUnsupportedFiles() throws {
        for name in ["A.NEF", "sub/B.heic", "._A.NEF", ".hidden/C.JPG", "notes.txt", "MOVIE.MOV"] { try env.addFile(name) }
        let names = Set(ImportScanner.enumerate([env.card]).map(\.lastPathComponent))
        #expect(names == ["A.NEF", "B.heic"])
    }

    @Test(arguments: ["nef", "ARW", "cr2", "CR3", "raf", "orf", "rw2", "dng", "pef", "srw"])
    func recognisesRawExtensions(_ ext: String) {
        #expect(SupportedFormats.kind(of: URL(filePath: "/x/photo.\(ext)")) == .raw)
    }

    // MARK: Deduplication

    @Test func skipsShotsImportedInAnEarlierSession() async throws {
        try env.addJPEG("DSC_0001.JPG")
        _ = try await env.importCard()
        try env.addJPEG("DSC_0002.JPG", capturedAt: "2026:12:16 09:31:00")

        let plan = ImportPlan(candidates: try await env.scan(), existingFingerprints: try env.service.existingFingerprints())
        #expect(plan.new.map(\.baseName) == ["DSC_0002"])
        #expect(plan.duplicates.map(\.baseName) == ["DSC_0001"])
        #expect(plan.selection(includingDuplicates: true).count == 2)
    }

    @Test func rawMatchesWithOrWithoutItsJpeg() async throws {
        try env.addFile("DSC_0001.NEF")
        let alone = try await env.scan()
        try env.addFile("DSC_0001.JPG", bytes: 50)
        let paired = try await env.scan()
        #expect(paired.count == 1)
        #expect(alone[0].fingerprint == paired[0].fingerprint)
    }

    @Test func reusedFilenamesAreNotDuplicates() async throws {
        try env.addJPEG("DSC_0001.JPG")
        let first = try await env.scan()[0].fingerprint
        try env.addJPEG("DSC_0001.JPG", capturedAt: "2027:01:01 00:00:00")
        #expect(try await env.scan()[0].fingerprint != first)
    }

    // MARK: Copying

    @Test func importCopiesFilesInCaptureOrder() async throws {
        try env.addJPEG("DSC_0001.JPG", capturedAt: "2026:12:16 11:00:00")
        try env.addJPEG("DSC_0002.JPG", capturedAt: "2026:12:16 10:00:00")
        let session = try await env.importCard()
        #expect(session.sortedShots.map(\.baseName) == ["DSC_0002", "DSC_0001"])
        #expect(env.filesOnDisk(session.id) == ["DSC_0001.JPG", "DSC_0002.JPG"])
        #expect(session.sortedShots[0].cameraModel == "Test Camera")
    }

    @Test func sameNameInDifferentFoldersDoesNotCollide() async throws {
        try env.addFile("a/DSC_0001.NEF", bytes: 100)
        try env.addFile("a/DSC_0001.JPG", bytes: 10)
        try env.addFile("b/DSC_0001.NEF", bytes: 200)
        let session = try await env.importCard()
        #expect(session.shots.count == 2)
        #expect(session.metrics.totalBytesOnDisk == 310)
        #expect(env.filesOnDisk(session.id).count == 3)
        for shot in session.shots {
            let onDisk = try shot.fileNames.reduce(0) {
                $0 + (try Data(contentsOf: env.storage.fileURL($1, in: session.id)).count)
            }
            #expect(Int64(onDisk) == shot.fileSizeBytes)
        }
    }

    @Test func unpluggingMidImportKeepsCleanCopies() async throws {
        for index in 1...5 { try env.addFile("DSC_000\(index).NEF", bytes: 100 + index) }
        let candidates = try await env.scan()
        let card = env.card
        let summary = try await env.service.importShots(candidates, title: "T", sourceFolderName: nil) { progress in
            if progress.completed == 2 { try? FileManager.default.removeItem(at: card) }
        }
        let session = try #require(summary.session)
        #expect(summary.importedCount == 2)
        #expect(summary.failedNames.count == 3)
        #expect(!summary.wasCancelled)
        #expect(session.shots.count == 2)
        #expect(env.filesOnDisk(session.id).count == 2)
    }

    @Test func failedJpegRollsBackItsWholePair() async throws {
        try env.addFile("DSC_0001.NEF")
        let jpeg = try env.addFile("DSC_0001.JPG")
        let candidates = try await env.scan()
        try FileManager.default.removeItem(at: jpeg)
        let summary = try await env.service.importShots(candidates, title: "T", sourceFolderName: nil)
        #expect(summary.session == nil)
        #expect(summary.failedNames == ["DSC_0001.NEF"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: env.storage.sessionsRoot.path).isEmpty)
    }

    @Test func cancellingKeepsWhatWasCopied() async throws {
        for index in 1...5 { try env.addFile("DSC_000\(index).NEF", bytes: 100 + index) }
        let candidates = try await env.scan()
        let service = env.service
        let task = Task { @MainActor in
            try await service.importShots(candidates, title: "T", sourceFolderName: nil) { progress in
                if progress.completed == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let summary = try await task.value
        let session = try #require(summary.session)
        #expect(summary.wasCancelled)
        #expect(session.shots.count == 3)
        #expect(env.filesOnDisk(session.id).count == 3)
    }

    @Test func stagedPhotosAreExcludedFromBackup() async throws {
        try env.addFile("DSC_0001.NEF")
        let session = try await env.importCard()
        for var url in [env.storage.root, env.storage.sessionsRoot, env.storage.directory(for: session.id)] {
            url.removeAllCachedResourceValues()
            #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
    }

    @Test func defaultTitleCoversTheShoot() async throws {
        try env.addJPEG("DSC_0001.JPG", capturedAt: "2026:12:14 11:00:00")
        let oneDay = ImportPlan(candidates: try await env.scan(), existingFingerprints: [])
        #expect(oneDay.defaultTitle.contains("14") && oneDay.defaultTitle.contains("2026"))
        try env.addJPEG("DSC_0002.JPG", capturedAt: "2026:12:16 11:00:00")
        let range = ImportPlan(candidates: try await env.scan(), existingFingerprints: [])
        #expect(range.defaultTitle.contains("14") && range.defaultTitle.contains("16"))
    }
}
