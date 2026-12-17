import CoreGraphics
import Foundation
import SwiftData
import Testing
import UIKit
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

    @Test(arguments: [
        (0.0, -200.0, 0.0, TriageStatus.maybe),     // long slow pull up
        (10.0, -40.0, -1200.0, .maybe),             // quick flick up
        (0.0, -40.0, -100.0, nil),
        (0.0, -200.0, 900.0, nil),                  // pushed back down
        (0.0, 300.0, 1500.0, nil),                  // down means nothing
    ] as [(Double, Double, Double, TriageStatus?)])
    func swipingUpIsMaybe(_ x: Double, _ y: Double, _ velocity: Double, _ expected: TriageStatus?) {
        let result = SwipeResolver.resolve(
            translation: CGSize(width: x, height: y), velocity: CGSize(width: 0, height: velocity), width: 400
        )
        #expect(result == expected)
    }

    @Test func maybesAreCountedApartAndUndone() {
        let shots = makeShots(3)
        let deck = CullingDeck(shots: shots)
        deck.decide(.maybe)
        deck.decide(.kept)
        let metrics = SessionMetrics(shots)
        #expect(metrics.maybe == 1 && metrics.unreviewed == 1 && metrics.total == 3)
        #expect(!metrics.isFullyDecided)
        deck.undo()
        #expect(deck.undo() == .maybe)
        #expect(shots[0].status == .unreviewed && deck.index == 0)
    }

    @Test func deckSkipsShotsDecidedWhileComparing() {
        let shots = makeShots(5)
        let deck = CullingDeck(shots: shots)
        deck.decide(.maybe)
        let model = CompareModel(shots: shots, startingAt: shots[1].id)
        #expect(model.panes == [0, 1])
        model.decide(.discarded, in: 1)
        #expect(model.panes == [0, 2])
        model.decide(.kept, in: 1)
        deck.record(model.changes)
        #expect(deck.current === shots[3])
        #expect(deck.undo() == .discarded)
        #expect(deck.current === shots[1])
        #expect(shots.map(\.status) == [.maybe, .unreviewed, .unreviewed, .unreviewed, .unreviewed])
        #expect(shots[1].discardedAt == nil)
        #expect(deck.next === shots[2], "no longer skipped")
    }

    @Test func comparingWithoutDecidingChangesNothing() {
        let shots = makeShots(3)
        let deck = CullingDeck(shots: shots)
        deck.record(CompareModel(shots: shots, startingAt: shots[0].id).changes)
        #expect(deck.index == 0 && !deck.canUndo)
    }

    @Test func keptPhotoStaysAsTheOneToBeat() {
        let shots = makeShots(4)
        shots.forEach { $0.status = .maybe }
        let model = CompareModel(shots: shots)
        model.decide(.kept, in: 0)
        #expect(model.panes == [0, 1])
        model.decide(.discarded, in: 1)
        #expect(model.panes == [0, 2])
        model.decide(.kept, in: 1)
        #expect(model.panes == [3, 2], "both kept, so the older one gives way")
        model.decide(.discarded, in: 0)
        #expect(model.undecidedCount == 0)
        #expect(shots.map(\.status) == [.kept, .discarded, .kept, .discarded])
        for _ in 0..<4 { model.undo() }
        #expect(model.panes == [0, 1] && !model.canUndo && model.changes.isEmpty)
        #expect(shots.allSatisfy { $0.status == .maybe })
    }

    @Test func panesNeverShowTheSamePhoto() {
        let model = CompareModel(shots: makeShots(3))
        model.step(0, by: 1)
        #expect(model.panes == [2, 1])
        model.step(0, by: 1)
        #expect(model.panes == [2, 1])
        model.show(1)
        #expect(model.panes == [2, 1] && model.active == 1)
    }

    @Test func neighborsLeaveOutDiscardedPhotos() {
        let shots = makeShots(6)
        shots[1].status = .discarded
        #expect(CompareModel.neighbors(of: shots[2], in: shots, reach: 1).map(\.sortOrder) == [0, 2, 3])
        shots.forEach { $0.status = .discarded }
        #expect(CompareModel.neighbors(of: shots[0], in: shots, reach: 1).map(\.sortOrder) == [0, 1])
    }

    @Test func linkedPhotosZoomTogether() {
        let link = ZoomLink()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let context = CGContext(
            data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let makeView = { (y: CGFloat) in
            let view = ZoomingPhotoScrollView()
            view.frame = CGRect(x: 0, y: y, width: 400, height: 400)
            view.photoPixelWidth = 6000
            view.link = link
            link.add(view)
            window.addSubview(view)
            view.setImage(context.makeImage())
            view.layoutIfNeeded()
            return view
        }
        let first = makeView(0), second = makeView(400)
        link.move(to: .init(scale: 4, center: CGPoint(x: 0.75, y: 0.5)), from: first)
        #expect(first.zoomScale == 1 && second.zoomScale == 4)
        #expect(abs((second.contentOffset.x + 200) / second.contentSize.width - 0.75) < 0.01)
        let late = makeView(0)
        #expect(late.zoomScale == 4, "a new photo opens on the same spot")
        #expect(abs(late.contentOffset.x - second.contentOffset.x) < 1)
        link.move(to: .init(), from: first)
        #expect(second.zoomScale == 1 && late.zoomScale == 1)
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
