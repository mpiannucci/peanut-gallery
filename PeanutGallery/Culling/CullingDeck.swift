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
        let previous: [CompareModel.Change]
        /// Shots decided away from the deck, which it then skips.
        var settled: Set<UUID> = []
    }

    private(set) var shots: [Shot]
    private(set) var index: Int
    private var history: [Decision] = []
    private var bursts: [Range<Int>]
    private var settled: Set<UUID> = []

    init(shots: [Shot], startingAt shotID: UUID? = nil) {
        self.shots = shots
        index = shots.firstIndex { $0.id == shotID } ?? 0
        bursts = BurstGrouper.ranges(in: shots)
    }

    var current: Shot? { shots.indices.contains(index) ? shots[index] : nil }
    var next: Shot? {
        let position = position(after: index)
        return shots.indices.contains(position) ? shots[position] : nil
    }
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
        history.append(Decision(index: index, previous: changed.map { CompareModel.Change(shots[$0]) }))
        for position in changed { shots[position].triage(decisions[shots[position].id]!) }
        index = position(after: last)
    }

    /// Takes in decisions already made while comparing as a single step, then moves on if the
    /// current shot was one of them.
    func record(_ changes: [CompareModel.Change]) {
        guard !changes.isEmpty else { return }
        let decided = Set(changes.filter { $0.shot.status.isDecided }.map(\.shot.id)).subtracting(settled)
        history.append(Decision(index: index, previous: changes, settled: decided))
        settled.formUnion(decided)
        if let current, decided.contains(current.id) { index = position(after: index) }
    }

    private func position(after position: Int) -> Int {
        shots.indices.first { $0 > position && !settled.contains(shots[$0].id) } ?? shots.count
    }

    /// Returns the status being undone, or `nil` when there is nothing left to undo.
    @discardableResult
    func undo() -> TriageStatus? {
        guard let last = history.popLast() else { return nil }
        index = last.index
        let undone = current?.status ?? .unreviewed
        last.previous.forEach { $0.revert() }
        settled.subtract(last.settled)
        return undone
    }

    /// Starts over with a new queue. Earlier decisions can no longer be undone.
    func restart(with shots: [Shot]) {
        self.shots = shots
        index = 0
        history = []
        settled = []
        bursts = BurstGrouper.ranges(in: shots)
    }
}

/// Turns the end of a drag into a decision.
enum SwipeResolver {
    static func resolve(translation: CGSize, velocity: CGSize, width: CGFloat) -> TriageStatus? {
        guard let direction = direction(of: translation) else { return nil }
        let distance = direction == .maybe ? translation.height : translation.width
        let speed = direction == .maybe ? velocity.height : velocity.width

        // A flick back toward the centre means the user changed their mind.
        let isReversing = speed * distance < 0 && abs(speed) > 200
        if isReversing { return nil }

        let isFlick = abs(distance) > 24 && abs(speed) > 600
        let isLongDrag = abs(distance) > threshold(width: width)
        return isFlick || isLongDrag ? direction : nil
    }

    /// Right keeps, left discards and up is a maybe. Dragging down means nothing.
    static func direction(of translation: CGSize) -> TriageStatus? {
        if abs(translation.width) > abs(translation.height) { return translation.width > 0 ? .kept : .discarded }
        return translation.height < 0 ? .maybe : nil
    }

    /// How close a drag is to counting, from 0 to 1.
    static func progress(of translation: CGSize, width: CGFloat) -> CGFloat {
        guard direction(of: translation) != nil else { return 0 }
        return min(1, max(abs(translation.width), abs(translation.height)) / threshold(width: width))
    }

    static func threshold(width: CGFloat) -> CGFloat { min(width * 0.28, 180) }
}
