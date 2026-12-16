import CoreGraphics
import Foundation
import SwiftData
import Testing
@testable import PeanutGallery

@MainActor
struct CullingTests {
    private func makeShots(_ count: Int) -> [Shot] {
        (0..<count).map {
            Shot(baseName: "DSC_\($0)", primaryFileName: "DSC_\($0).NEF", mediaKind: .raw,
                 fileSizeBytes: 1, fingerprint: "\($0)", sortOrder: $0)
        }
    }

    @Test func decisionsAdvanceAndSetStatus() {
        let deck = CullingDeck(shots: makeShots(2))
        deck.decide(.kept)
        deck.decide(.discarded)
        #expect(deck.shots.map(\.status) == [.kept, .discarded])
        #expect(deck.isFinished)
        deck.decide(.kept)
        #expect(deck.index == 2)
    }

    @Test func undoWalksBackThroughEveryDecision() {
        let shots = makeShots(3)
        shots[1].status = .kept
        let deck = CullingDeck(shots: shots)
        deck.decide(.kept)
        deck.decide(.discarded)
        deck.decide(.discarded)
        #expect(deck.undo() == .discarded)
        #expect(deck.undo() == .discarded)
        #expect(shots[1].status == .kept, "returns to the status it had before, not to unreviewed")
        #expect(deck.undo() == .kept)
        #expect(deck.index == 0 && shots[0].status == .unreviewed)
        #expect(deck.undo() == nil)
    }

    @Test func opensAtRequestedShot() {
        let shots = makeShots(5)
        let deck = CullingDeck(shots: shots, startingAt: shots[2].id)
        #expect(deck.current === shots[2])
        #expect(deck.prewarmWindow.map(\.sortOrder) == [2, 3, 4, 1])
    }

    @Test(arguments: [
        (200.0, 0.0, 0.0, TriageStatus.kept),       // long slow drag
        (-200.0, 0.0, 0.0, .discarded),
        (40.0, 0.0, 1200.0, .kept),                 // quick flick
        (-40.0, 10.0, -1200.0, .discarded),
        (40.0, 0.0, 100.0, nil),                    // small accidental drag
        (10.0, 0.0, 1500.0, nil),                   // twitch
        (130.0, 300.0, 0.0, nil),                   // mostly vertical
        (200.0, 0.0, -900.0, nil),                  // flicked back
    ] as [(Double, Double, Double, TriageStatus?)])
    func swipeResolution(_ x: Double, _ y: Double, _ velocity: Double, _ expected: TriageStatus?) {
        let result = SwipeResolver.resolve(
            translation: CGSize(width: x, height: y), velocity: CGSize(width: velocity, height: 0), width: 400
        )
        #expect(result == expected)
    }

    /// Triage must stay far below one 120Hz frame (8.3ms) even for a large shoot.
    @Test func triageBookkeepingIsFastForLargeSessions() async throws {
        let env = try TestEnvironment()
        let session = ImportSession(title: "Big")
        env.context.insert(session)
        session.shots = makeShots(1000)
        try env.context.save()
        let deck = CullingDeck(shots: session.sortedShots)
        let elapsed = ContinuousClock().measure {
            for _ in 0..<100 { deck.decide(.kept) }
        }
        #expect(elapsed / 100 < .milliseconds(2))
        #expect(session.metrics.kept == 100)
    }
}
