import CoreGraphics
import Foundation

/// The ordered queue being culled, with multi-step undo.
///
/// The queue is fixed when the deck opens, so triaging a shot never reshuffles what follows.
@MainActor
@Observable
final class CullingDeck {
    private struct Decision {
        let index: Int
        let previousStatus: TriageStatus
    }

    private(set) var shots: [Shot]
    private(set) var index: Int
    private var history: [Decision] = []

    init(shots: [Shot], startingAt shotID: UUID? = nil) {
        self.shots = shots
        index = shots.firstIndex { $0.id == shotID } ?? 0
    }

    var current: Shot? { shots.indices.contains(index) ? shots[index] : nil }
    var next: Shot? { shots.indices.contains(index + 1) ? shots[index + 1] : nil }
    var canUndo: Bool { !history.isEmpty }
    var isFinished: Bool { index >= shots.count }

    /// The current shot plus those worth decoding ahead of time, most urgent first.
    var prewarmWindow: [Shot] {
        [0, 1, 2, 3, -1].map { index + $0 }.filter(shots.indices.contains).map { shots[$0] }
    }

    func decide(_ status: TriageStatus) {
        guard let current else { return }
        history.append(Decision(index: index, previousStatus: current.status))
        current.status = status
        index += 1
    }

    /// Returns the status being undone, or `nil` when there is nothing left to undo.
    @discardableResult
    func undo() -> TriageStatus? {
        guard let last = history.popLast() else { return nil }
        let undone = shots[last.index].status
        shots[last.index].status = last.previousStatus
        index = last.index
        return undone
    }

    /// Starts over with a new queue. Earlier decisions can no longer be undone.
    func restart(with shots: [Shot]) {
        self.shots = shots
        index = 0
        history = []
    }
}

/// Turns the end of a drag into a decision.
enum SwipeResolver {
    static func resolve(translation: CGSize, velocity: CGSize, width: CGFloat) -> TriageStatus? {
        let distance = translation.width
        let isHorizontal = abs(distance) > abs(translation.height)
        guard isHorizontal else { return nil }
        let direction: TriageStatus = distance > 0 ? .kept : .discarded

        // A flick back toward the centre means the user changed their mind.
        let isReversing = velocity.width * distance < 0 && abs(velocity.width) > 200
        if isReversing { return nil }

        let isFlick = abs(distance) > 24 && abs(velocity.width) > 600
        let isLongDrag = abs(distance) > threshold(width: width)
        return isFlick || isLongDrag ? direction : nil
    }

    static func threshold(width: CGFloat) -> CGFloat { min(width * 0.28, 180) }
}
