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
        /// Every shot changed, with what it was before.
        let previous: [(index: Int, status: TriageStatus, discardedAt: Date?)]
    }

    private(set) var shots: [Shot]
    private(set) var index: Int
    private var history: [Decision] = []
    private var bursts: [Range<Int>]

    init(shots: [Shot], startingAt shotID: UUID? = nil) {
        self.shots = shots
        index = shots.firstIndex { $0.id == shotID } ?? 0
        bursts = BurstGrouper.ranges(in: shots)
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
        decide([current.id: status])
    }

    /// The burst around the current shot, if it is part of one.
    var currentBurst: [Shot]? {
        bursts.first { $0.contains(index) }.map { Array(shots[$0]) }
    }

    /// Decides several shots as a single step, then moves past the last of them.
    func decide(_ decisions: [UUID: TriageStatus]) {
        let changed = shots.indices.filter { decisions[shots[$0].id] != nil }
        guard let last = changed.last else { return }
        history.append(Decision(
            index: index, previous: changed.map { ($0, shots[$0].status, shots[$0].discardedAt) }
        ))
        for position in changed { shots[position].triage(decisions[shots[position].id]!) }
        index = last + 1
    }

    /// Returns the status being undone, or `nil` when there is nothing left to undo.
    @discardableResult
    func undo() -> TriageStatus? {
        guard let last = history.popLast() else { return nil }
        let undone = shots[last.index].status
        for item in last.previous {
            shots[item.index].status = item.status
            shots[item.index].discardedAt = item.discardedAt
        }
        index = last.index
        return undone
    }

    /// Starts over with a new queue. Earlier decisions can no longer be undone.
    func restart(with shots: [Shot]) {
        self.shots = shots
        index = 0
        history = []
        bursts = BurstGrouper.ranges(in: shots)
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
