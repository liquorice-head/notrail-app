import Foundation

/// The cloud state a device last acknowledged for one note. Text notes do not
/// need their plaintext cached in the receipt.
public struct CloudNoteMergeBase: Codable, Sendable {
    let id: UUID
    let isProtected: Bool
    let board: Board?
    let trip: Trip?

    public init?(_ item: CloudLibraryItem) {
        guard case .note(let note) = item.restoringLegacyMetadata else { return nil }
        id = note.id
        isProtected = note.sealed != nil
        board = note.board
        trip = note.trip
    }
}

public enum CloudNoteMergeConflict: LocalizedError, Equatable {
    case missingStructuredBase, protectionChanged

    public var errorDescription: String? {
        switch self {
        case .missingStructuredBase: "Both devices changed this item. Sync is paused to preserve both edits."
        case .protectionChanged: "The note was locked on another device while it was being edited. Both versions were preserved."
        }
    }
}

extension Note {
    /// Keep the existing winner for concurrent changes to the same entry while
    /// applying independent edits, additions and deletions from both devices.
    func mergingStructuredConflict(from other: Note, base: CloudNoteMergeBase) throws -> Note? {
        var merged = self
        if let board, let alternative = other.board, let ancestor = base.board {
            merged.board?.lanes = mergeEntries(board.lanes, alternative.lanes, base: ancestor.lanes)
            merged.board?.cards = mergeEntries(board.cards, alternative.cards, base: ancestor.cards)
            return merged
        }
        guard var trip, let alternative = other.trip, let ancestor = base.trip else { return nil }
        if trip.destination == ancestor.destination { trip.destination = alternative.destination }
        if trip.startDate == ancestor.startDate, trip.endDate == ancestor.endDate {
            trip.startDate = alternative.startDate
            trip.endDate = alternative.endDate
        }
        for date in Set(ancestor.days.keys).union(alternative.days.keys) where trip.days[date] == ancestor.days[date] {
            trip.days[date] = alternative.days[date]
        }
        if trip.bookmarks == ancestor.bookmarks { trip.bookmarks = alternative.bookmarks }
        if trip.preparation == ancestor.preparation { trip.preparation = alternative.preparation }
        if trip.cover == ancestor.cover { trip.cover = alternative.cover }
        var categoryNames: Set<String> = []
        trip.categories = mergeEntries(trip.categories, alternative.categories, base: ancestor.categories).filter {
            categoryNames.insert(Trip.normalizedCategoryName($0.name)).inserted
        }
        trip.bookings = mergeEntries(trip.bookings, alternative.bookings, base: ancestor.bookings)
        let categoryIDs = Set(trip.categories.map(\.id))
        for index in trip.bookings.indices {
            if case .category(let id) = trip.bookings[index].categoryAssignment, !categoryIDs.contains(id) {
                trip.bookings[index].categoryAssignment = .uncategorized
            }
        }
        merged.trip = trip

        let used = trip.referencedAttachmentIDs
        let formerlyUsed = self.trip?.referencedAttachmentIDs ?? []
        merged.attachments.removeAll { formerlyUsed.contains($0.id) && !used.contains($0.id) }
        var attachmentIDs = Set(merged.attachments.map(\.id))
        merged.attachments += other.attachments.filter { used.contains($0.id) && attachmentIDs.insert($0.id).inserted }
        if let receipts = other.tripShareOperationIDs {
            merged.tripShareOperationIDs = Set(merged.tripShareOperationIDs ?? []).union(receipts)
                .sorted { $0.uuidString < $1.uuidString }
        }
        guard merged.hasValidTrip else { throw LibraryDisk.Failure.invalidTrip }
        return merged
    }

    func resolvingProtectionConflict(with edit: Note, key: Data) throws -> Note {
        guard let envelope = sealed else { throw CloudNoteMergeConflict.protectionChanged }
        guard edit.attachments.isEmpty, edit.background?.assets.isEmpty != false,
              edit.board == nil, edit.trip == nil, edit.voice == nil, edit.voiceRecordings?.isEmpty != false else {
            throw Vault.Failure.attachmentsUnsupported
        }
        var unlocked = try Vault.open(self, key: key)
        let versions = unlocked.versions
        unlocked.mergeVersions(from: edit, includeCurrentBodies: true)
        guard unlocked.versions != versions else { return self }
        var merged = self
        merged.sealed = try Vault.seal(unlocked, salt: envelope.salt, key: key)
        merged.modified = max(modified, edit.modified)
        return merged
    }
}

private func mergeEntries<Entry: Identifiable & Equatable>(
    _ preferred: [Entry], _ alternative: [Entry], base: [Entry]
) -> [Entry] {
    let preferredByID = indexEntries(preferred)
    let alternativeByID = indexEntries(alternative)
    let baseByID = indexEntries(base)
    var seen: Set<Entry.ID> = []
    return (preferred + alternative).compactMap { entry in
        let id = entry.id
        guard seen.insert(id).inserted else { return nil }
        let preferredEntry = preferredByID[id]
        return preferredEntry == baseByID[id] ? alternativeByID[id] : preferredEntry
    }
}

private func indexEntries<Entry: Identifiable>(_ entries: [Entry]) -> [Entry.ID: Entry] {
    Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
}
