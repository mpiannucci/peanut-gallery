import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftData
import Testing
@testable import PeanutGallery

private let day: TimeInterval = 86_400

@MainActor
private func shot(_ index: Int, at time: TimeInterval?, camera: String = "Z 6") -> Shot {
    var metadata = PhotoMetadata()
    metadata.capturedAt = time.map { Date(timeIntervalSince1970: $0) }
    metadata.cameraModel = camera
    return Shot(
        baseName: "DSC_\(index)", primaryFileName: "DSC_\(index).NEF", mediaKind: .raw,
        fileSizeBytes: 1, fingerprint: "\(index)", metadata: metadata, sortOrder: index
    )
}

@MainActor
struct RetentionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func countsFromDiscardOrFromTurningOnWhicheverIsLater() {
        let shot = shot(1, at: 0)
        shot.triage(.discarded, at: now - 30 * day)
        let policy = RetentionPolicy(days: 7, start: now - 2 * day)
        #expect(policy.daysLeft(for: shot, now: now) == 5)
        shot.triage(.kept)
        #expect(shot.discardedAt == nil)
        #expect(policy.deadline(for: shot) == nil)
        shot.triage(.discarded, at: now)
        #expect(policy.daysLeft(for: shot, now: now) == 7)
        #expect(RetentionPolicy(days: 0, start: now).deadline(for: shot) == nil)
    }

    @Test func deletesOnlyExpiredDiscards() async throws {
        let env = try TestEnvironment()
        for index in 1...4 { try env.addFile("DSC_000\(index).NEF", bytes: index * 100) }
        let session = try await env.importCard()
        let shots = session.shots.sorted { $0.baseName < $1.baseName }
        shots[0].triage(.discarded, at: now - 8 * day)
        shots[1].triage(.discarded, at: now - 6 * day)
        shots[2].triage(.kept, at: now - 8 * day)
        let policy = RetentionPolicy(days: 7, start: now - 60 * day)
        #expect(try env.library.purgeExpired(RetentionPolicy(days: 0, start: .distantPast), now: now) == 0)
        #expect(try env.library.purgeExpired(policy, now: now) == 100)
        #expect(env.filesOnDisk(session.id) == ["DSC_0002.NEF", "DSC_0003.NEF", "DSC_0004.NEF"])
    }

    @Test func launchStampsOlderDiscards() async throws {
        let env = try TestEnvironment()
        try env.addFile("DSC_0001.NEF")
        let shot = try await env.importCard().shots[0]
        shot.status = .discarded
        env.library.reconcile()
        #expect(try #require(shot.discardedAt).timeIntervalSinceNow > -5)
    }
}

@MainActor
struct BurstTests {
    @Test func groupsCloseRunsFromOneCamera() {
        var times: [TimeInterval?] = [0, 0.1, 0.2, 0.3, 10, 10.5, 20, 21, 22, 40]
        times += [nil, nil, nil]
        let shots = times.enumerated().map { shot($0, at: $1) }
        #expect(BurstGrouper.ranges(in: shots) == [0..<4, 6..<9])
        let mixed = (0..<6).map { shot($0, at: 0, camera: $0 < 4 ? "A" : "B") }
        #expect(BurstGrouper.ranges(in: mixed) == [0..<4])
        #expect(BurstGrouper.ranges(in: []) == [])
    }

    @Test func decidingABurstIsOneUndoStep() {
        let shots = (0..<5).map { shot($0, at: $0 < 4 ? 0 : 100) }
        let deck = CullingDeck(shots: shots)
        deck.decide(.discarded)
        #expect(deck.currentBurst?.count == 4)
        let decisions = Dictionary(uniqueKeysWithValues: shots[0..<4].map {
            ($0.id, $0.sortOrder == 2 ? TriageStatus.kept : .discarded)
        })
        deck.decide(decisions)
        #expect(deck.index == 4 && deck.currentBurst == nil)
        #expect(shots.map(\.status) == [.discarded, .discarded, .kept, .discarded, .unreviewed])
        deck.undo()
        #expect(deck.index == 1)
        #expect(shots.map(\.status) == [.discarded, .unreviewed, .unreviewed, .unreviewed, .unreviewed])
        #expect(shots[0].discardedAt != nil && shots[1].discardedAt == nil)
    }
}

struct SharpnessTests {
    static let samples = (try? FileManager.default.contentsOfDirectory(
        at: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "RawSamples"),
        includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "NEF" }) ?? []

    private func blurred(_ image: CGImage, _ radius: Double, motion: Bool = false) async -> CGImage {
        await ImageWork.run(.renders) { Self.blur(image, radius, motion: motion) }
    }

    private static func blur(_ image: CGImage, _ radius: Double, motion: Bool) -> CGImage {
        let input = CIImage(cgImage: image)
        let clamped = input.clampedToExtent()
        let output = motion
            ? clamped.applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: radius])
            : clamped.applyingGaussianBlur(sigma: radius)
        return ImageDecoder.context.createCGImage(
            output, from: input.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)!
    }

    @Test(arguments: samples)
    func blurLowersScore(_ url: URL) async throws {
        let source = ImageSource(id: UUID(), primaryURL: url, pairedJpegURL: nil, thumbnailURL: url, isRaw: true)
        let image = try #require(await ImageWork.run(.previews) { ImageDecoder.preview(for: source, maxPixelSize: 2048) })
        let sharp = try #require(SharpnessAnalyzer.score(image))
        let slight = SharpnessAnalyzer.score(await blurred(image, 1.5)) ?? 0
        let heavy = SharpnessAnalyzer.score(await blurred(image, 4)) ?? 0
        let motion = SharpnessAnalyzer.score(await blurred(image, 8, motion: true)) ?? 0
        #expect(sharp > slight && slight > heavy && sharp > motion)
        #expect(!SharpnessAnalyzer.isSoft(sharp))
        #expect(SharpnessAnalyzer.isSoft(SharpnessAnalyzer.score(await blurred(image, 4))))
        #expect(SharpnessAnalyzer.isSoft(SharpnessAnalyzer.score(await blurred(image, 8, motion: true))))
    }

    @Test func plainSkyIsNotJudged() throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeJPEG(at: url, capturedAt: "2026:12:16 09:30:00", width: 1200, height: 800, orientation: 1)
        let source = ImageSource(id: UUID(), primaryURL: url, pairedJpegURL: nil, thumbnailURL: url, isRaw: false)
        #expect(SharpnessAnalyzer.score(try #require(ImageDecoder.preview(for: source, maxPixelSize: 2048))) == nil)
    }
}

@MainActor
struct CardTests {
    @Test func reviewsInPlaceThenCopiesOnlyKeepers() async throws {
        let env = try TestEnvironment()
        let root = env.base.appending(path: "Card")
        try env.addFile("DSC_0001.NEF", bytes: 100)
        try env.addFile("DSC_0001.JPG", bytes: 10)
        try env.addFile("DSC_0002.NEF", bytes: 200)
        try env.addFile("../101NIKON/DSC_0001.NEF", bytes: 300)
        let candidates = try await ImportScanner.scan([root]) { _, _ in }
        let session = try env.service.createCardSession(candidates, folder: root, title: "Card")
        #expect(env.filesOnDisk(session.id).isEmpty)
        #expect(session.metrics.totalBytesOnDisk == 0 && session.metrics.onCard == 3)
        #expect(try env.service.existingFingerprints().isEmpty)

        await env.library.cards.refresh(session)
        #expect(env.library.cards.isConnected(session))
        for shot in session.shots {
            let source = try #require(env.library.imageSource(for: shot))
            #expect(FileManager.default.fileExists(atPath: source.primaryURL.path))
        }

        // Both photos named DSC_0001 are kept; the other is discarded.
        for shot in session.shots { shot.triage(shot.baseName == "DSC_0001" ? .kept : .discarded) }
        let summary = try await env.service.copyKept(in: session, library: env.library)
        #expect(summary.copiedCount == 2 && summary.failedNames.isEmpty)
        #expect(env.filesOnDisk(session.id).count == 3)
        #expect(session.metrics.totalBytesOnDisk == 410)
        #expect(session.metrics.keptOnCard == 0 && session.metrics.onCard == 1)

        env.library.reconcile()
        #expect(env.filesOnDisk(session.id).count == 3)
        #expect(try env.library.purgeDiscarded(in: session) == 0)
        #expect(ImportScanner.enumerate([root]).count == 4, "the card is never changed")
        #expect(env.filesOnDisk(session.id).count == 3)
    }

    @Test func removingACardPhotoNeverDeletesACopiedNamesake() async throws {
        let env = try TestEnvironment()
        try env.addFile("DSC_0001.NEF", bytes: 100)
        try env.addFile("../101NIKON/DSC_0001.NEF", bytes: 300)
        let root = env.base.appending(path: "Card")
        let session = try env.service.createCardSession(
            try await ImportScanner.scan([root]) { _, _ in }, folder: root, title: "Card"
        )
        await env.library.cards.refresh(session)
        session.shots[0].triage(.kept)
        session.shots[1].triage(.discarded)
        _ = try await env.service.copyKept(in: session, library: env.library)
        try env.library.purgeDiscarded(in: session)
        #expect(env.filesOnDisk(session.id) == ["DSC_0001.NEF"])
    }

    @Test func refusesAPhotoThatChangedOnTheCard() async throws {
        let env = try TestEnvironment()
        let url = try env.addFile("DSC_0001.NEF", bytes: 100)
        let root = env.base.appending(path: "Card")
        let session = try env.service.createCardSession(
            try await ImportScanner.scan([root]) { _, _ in }, folder: root, title: "Card"
        )
        await env.library.cards.refresh(session)
        session.shots[0].triage(.kept)
        try Data(count: 555).write(to: url)
        let summary = try await env.service.copyKept(in: session, library: env.library)
        #expect(summary.copiedCount == 0 && summary.failedNames == ["DSC_0001.NEF"])
        #expect(env.filesOnDisk(session.id).isEmpty)
        #expect(session.shots[0].isOnCard)
    }

    @Test func reconnectsOnlyToTheSamePhotos() async throws {
        let env = try TestEnvironment()
        try env.addFile("DSC_0001.NEF")
        let root = env.base.appending(path: "Card")
        let session = try env.service.createCardSession(
            try await ImportScanner.scan([root]) { _, _ in }, folder: root, title: "Card"
        )
        let moved = env.base.appending(path: "Moved")
        try FileManager.default.copyItem(at: root, to: moved)
        #expect(!env.library.cards.isConnected(session))
        #expect(try !env.library.cards.reconnect(session, to: env.base))
        #expect(try env.library.cards.reconnect(session, to: moved))
        #expect(env.library.cards.isConnected(session))
    }
}
