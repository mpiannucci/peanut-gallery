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
        #expect(deck.prewarmWindow.map(\.sortOrder) == [2, 3, 1, 4, 0])
    }

    @Test(arguments: [
        (0.0, -200.0, 0.0, DeckSwipe.keep),     // long slow drag
        (0.0, 200.0, 0.0, .discard),
        (-200.0, 0.0, 0.0, .next),
        (200.0, 0.0, 0.0, .previous),
        (10.0, -40.0, -1200.0, .keep),          // quick flick
        (0.0, 40.0, 1200.0, .discard),
        (-40.0, 10.0, -1200.0, .next),
        (40.0, 0.0, 1200.0, .previous),
        (40.0, 0.0, 100.0, nil),                // small accidental drag
        (0.0, 10.0, 1500.0, nil),               // twitch
        (0.0, -200.0, 900.0, nil),              // flicked back
        (-200.0, 0.0, 900.0, nil),
    ] as [(Double, Double, Double, DeckSwipe?)])
    func swipeResolution(_ x: Double, _ y: Double, _ speed: Double, _ expected: DeckSwipe?) throws {
        let translation = CGSize(width: x, height: y)
        let axis = try #require(SwipeResolver.axis(of: translation))
        let velocity = axis == .horizontal ? CGSize(width: speed, height: 0) : CGSize(width: 0, height: speed)
        #expect(SwipeResolver.resolve(translation: translation, velocity: velocity, axis: axis, width: 400) == expected)
    }

    @Test func directionWaitsForRealMovement() {
        #expect(SwipeResolver.axis(of: .zero) == nil)
        #expect(SwipeResolver.axis(of: CGSize(width: 1, height: 3)) == nil)
        #expect(SwipeResolver.axis(of: CGSize(width: 12, height: 3)) == .horizontal)
        #expect(SwipeResolver.axis(of: CGSize(width: 3, height: -12)) == .vertical)
    }

    @Test func dragCommitsToOneDirection() {
        var drag = SwipeDrag()
        drag.follow(CGSize(width: 0, height: 0), hasPrevious: true, hasNext: true)
        #expect(drag.offset == .zero)
        drag.follow(CGSize(width: -20, height: 2), hasPrevious: true, hasNext: true)
        drag.follow(CGSize(width: -150, height: 220), hasPrevious: true, hasNext: true)
        #expect(drag.isPaging && drag.offset == CGSize(width: -150, height: 0))
        #expect(drag.finish((CGSize(width: -150, height: 220), .zero), width: 400) == .next)
        drag.follow(CGSize(width: 3, height: -90), hasPrevious: true, hasNext: true)
        #expect(!drag.isPaging, "the next drag chooses afresh")
        #expect(drag.finish(nil, width: 400) == nil)
    }

    @Test func compareNeighborsMatchWhereSwipingGoes() {
        let shots = makeShots(4)
        let model = CompareModel(shots: shots, startingAt: shots[1].id)
        #expect(model.panes == [0, 1])
        #expect(model.neighbor(of: 0, by: 1) === shots[2] && model.neighbor(of: 0, by: -1) == nil)
        model.step(0, by: 1)
        #expect(model.shot(in: 0) === shots[2])
    }

    @Test func repeatingADecisionInCompareDoesNothing() {
        let model = CompareModel(shots: makeShots(3))
        model.decide(.kept, in: 0)
        let panes = model.panes
        model.decide(.kept, in: 0)
        #expect(model.panes == panes && model.changes.count == 1)
        model.undo()
        #expect(!model.canUndo)
    }

    @Test func curvedSwipeKeepsTheMeaningItStartedWith() {
        let result = SwipeResolver.resolve(
            translation: CGSize(width: -150, height: 220), velocity: .zero, axis: .horizontal, width: 400
        )
        #expect(result == .next)
    }

    @Test func pagingDecidesNothingAndStopsAtTheEnds() {
        let shots = makeShots(3)
        let deck = CullingDeck(shots: shots)
        #expect(!deck.move(by: -1))
        #expect(deck.move(by: 1) && deck.move(by: 1))
        #expect(deck.current === shots[2] && !deck.canUndo)
        #expect(deck.move(by: 1) && deck.isFinished)
        #expect(!deck.move(by: 1))
        #expect(deck.move(by: -1) && deck.current === shots[2])
        #expect(shots.allSatisfy { $0.status == .unreviewed })
    }

    @Test func undoReturnsToTheDecidedShotAfterPagingAway() {
        let shots = makeShots(5)
        let deck = CullingDeck(shots: shots, startingAt: shots[1].id)
        deck.decide(.kept)
        _ = deck.move(by: 1)
        _ = deck.move(by: 1)
        #expect(deck.undo() == .kept)
        #expect(deck.current === shots[1] && shots[1].status == .unreviewed)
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
