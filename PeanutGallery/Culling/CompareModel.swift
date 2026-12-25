import Foundation

/// Puts two photos at a time in front of the user until every candidate is settled.
///
/// A kept photo stays on screen as the one to beat. A discarded one makes way for the next
/// candidate that still needs a decision.
@MainActor
@Observable
final class CompareModel {
    struct Change {
        let shot: Shot
        let status: TriageStatus
        let discardedAt: Date?

        init(_ shot: Shot) {
            self.shot = shot
            status = shot.status
            discardedAt = shot.discardedAt
        }

        func revert() {
            shot.status = status
            shot.discardedAt = discardedAt
        }
    }

    private struct Step {
        let change: Change
        let panes: [Int]
        let active: Int
    }

    let shots: [Shot]
    /// Positions in `shots` of the photos on screen. Always two different ones.
    private(set) var panes: [Int]
    /// The pane that the filmstrip changes.
    var active: Int
    private var history: [Step] = []
    private let originals: [Change]

    /// Needs at least two shots. Starts on `shotID` and the photo before it, or else the first
    /// two that need a decision.
    init(shots: [Shot], startingAt shotID: UUID? = nil) {
        precondition(shots.count > 1)
        self.shots = shots
        originals = shots.map(Change.init)
        if let start = shots.firstIndex(where: { $0.id == shotID }) {
            panes = start > 0 ? [start - 1, start] : [0, 1]
            active = start > 0 ? 0 : 1
        } else {
            let first = shots.firstIndex { !$0.status.isDecided } ?? 0
            let second = shots.indices.first { $0 > first && !shots[$0].status.isDecided }
            panes = [first, second ?? (first == 0 ? 1 : 0)]
            active = 1
        }
    }

    var undecidedCount: Int { shots.count { !$0.status.isDecided } }
    var canUndo: Bool { !history.isEmpty }

    /// What each changed shot was before comparing began.
    var changes: [Change] { originals.filter { $0.status != $0.shot.status } }

    func shot(in pane: Int) -> Shot { shots[panes[pane]] }

    func decide(_ status: TriageStatus, in pane: Int) {
        let shot = shot(in: pane)
        guard shot.status != status else { return }
        history.append(Step(change: Change(shot), panes: panes, active: active))
        shot.triage(status)
        active = pane
        if status == .discarded {
            advance(pane)
        } else if self.shot(in: 1 - pane).status.isDecided {
            // Both are settled, so bring in a challenger for the photo just kept.
            advance(1 - pane)
        }
    }

    func undo() {
        guard let last = history.popLast() else { return }
        last.change.revert()
        panes = last.panes
        active = last.active
    }

    /// Shows a photo in the active pane, or activates the pane already showing it.
    func show(_ position: Int) {
        guard shots.indices.contains(position) else { return }
        if panes[1 - active] == position { active = 1 - active } else { panes[active] = position }
    }

    /// Moves a pane to the neighboring photo, skipping the one in the other pane.
    func step(_ pane: Int, by offset: Int) {
        active = pane
        if let position = position(from: pane, by: offset) { panes[pane] = position }
    }

    /// The photo that `step` would show.
    func neighbor(of pane: Int, by offset: Int) -> Shot? {
        position(from: pane, by: offset).map { shots[$0] }
    }

    private func position(from pane: Int, by offset: Int) -> Int? {
        var position = panes[pane] + offset
        if position == panes[1 - pane] { position += offset }
        return shots.indices.contains(position) ? position : nil
    }

    private func advance(_ pane: Int) {
        let current = panes[pane]
        let order = Array(shots.indices.filter { $0 > current }) + shots.indices.filter { $0 < current }
        guard let next = order.first(where: { $0 != panes[1 - pane] && !shots[$0].status.isDecided }) else { return }
        panes[pane] = next
        active = pane
    }

    /// The photos taken just before and after `shot` that haven't been ruled out.
    static func neighbors(of shot: Shot, in shots: [Shot], reach: Int = 15) -> [Shot] {
        var pool = shots.filter { $0.id == shot.id || $0.status != .discarded }
        if pool.count < 2 { pool = shots }
        guard let position = pool.firstIndex(where: { $0.id == shot.id }) else { return [] }
        return Array(pool[max(0, position - reach)...min(pool.count - 1, position + reach)])
    }
}
