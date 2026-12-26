import Foundation

extension Trip {
    public enum ItemLocation: Hashable, Codable, Sendable {
        case bookmarks
        case preparation
        case day(String)
    }

    /// Stored dates outside the current range remain available so their plans
    /// can be read or moved back into the visible trip.
    public func day(at location: ItemLocation) -> Day? {
        switch location {
        case .bookmarks: return bookmarks
        case .preparation: return preparation
        case .day(let date):
            if let stored = days[date] { return stored }
            return dateKeys.contains(date) ? Day() : nil
        }
    }

    @discardableResult
    public mutating func setDay(_ plan: Day, at location: ItemLocation) -> Bool {
        switch location {
        case .bookmarks: bookmarks = plan
        case .preparation: preparation = plan
        case .day(let date):
            guard day(at: location) != nil else { return false }
            if plan == Day() { days[date] = nil }
            else { days[date] = plan }
        }
        return true
    }

    /// Save an item edit and optional day change together, including the item's
    /// nested Markdown and resources. Reject stale edits before either day changes.
    @discardableResult
    public mutating func saveEditedDay(_ plan: Day, replacing base: Day, at source: ItemLocation,
                                       moving item: UUID? = nil, to date: String? = nil) -> Bool {
        guard day(at: source) == base else { return false }
        if case .day(let key) = source, !dateKeys.contains(key) { return false }
        var revised = self
        var committed = plan
        let assigned = committed.commitDraftIDs(replacing: base)
        guard revised.setDay(committed, at: source) else { return false }
        if let date {
            guard case .day = source, let item, dateKeys.contains(date),
                  revised.moveItem(assigned[item] ?? item, from: source, to: .day(date)) else { return false }
        }
        self = revised
        return true
    }

    /// Move the item and its indented Markdown, matching the time when moving into a day.
    @discardableResult
    public mutating func moveItem(_ id: UUID, from source: ItemLocation, to destination: ItemLocation) -> Bool {
        guard var origin = day(at: source) else { return false }
        if source == destination { return origin.markdownChecklistItems.contains { $0.id == id } }
        let matchTime = if case .day = destination { true } else { false }
        guard var target = day(at: destination),
              origin.transferChecklistItem(id, to: &target, matchTime: matchTime) else { return false }
        setDay(origin, at: source)
        setDay(target, at: destination)
        return true
    }

    public struct ItemMoveUndo: Sendable {
        public let source: ItemLocation
        fileprivate let destination: ItemLocation
        fileprivate let sourceBefore: Day
        fileprivate let destinationBefore: Day
        fileprivate let sourceAfter: Day
        fileprivate let destinationAfter: Day
    }

    /// Keep the exact ordering and Markdown in both lists for a local undo.
    public mutating func moveItemWithUndo(_ id: UUID, from source: ItemLocation,
                                         to destination: ItemLocation) -> ItemMoveUndo? {
        guard source != destination, let sourceBefore = day(at: source),
              let destinationBefore = day(at: destination) else { return nil }
        var updated = self
        guard updated.moveItem(id, from: source, to: destination),
              let sourceAfter = updated.day(at: source),
              let destinationAfter = updated.day(at: destination) else { return nil }
        self = updated
        return ItemMoveUndo(source: source, destination: destination, sourceBefore: sourceBefore,
                            destinationBefore: destinationBefore, sourceAfter: sourceAfter,
                            destinationAfter: destinationAfter)
    }

    /// Restore only the lists changed by the move. A subsequent edit to either
    /// one invalidates the undo rather than overwriting newer content.
    public mutating func undoItemMove(_ move: ItemMoveUndo) -> Bool {
        guard day(at: move.source) == move.sourceAfter,
              day(at: move.destination) == move.destinationAfter else { return false }
        setDay(move.sourceBefore, at: move.source)
        setDay(move.destinationBefore, at: move.destination)
        return true
    }

    /// Reorder siblings while keeping each item's nested content with it.
    /// A nil relative item places it after the last sibling.
    @discardableResult
    public mutating func reorderItem(_ id: UUID, at location: ItemLocation,
                                     relativeTo targetID: UUID?, after: Bool = false) -> Bool {
        guard var plan = day(at: location), plan.reorderChecklistItem(id, relativeTo: targetID, after: after) else {
            return false
        }
        return setDay(plan, at: location)
    }
}
