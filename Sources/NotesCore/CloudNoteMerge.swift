import Foundation

/// The cloud state a device last acknowledged for one note. Text notes do not
/// need their plaintext cached in the receipt.
public struct CloudNoteMergeBase: Codable, Sendable {
    let id: UUID
    let isProtected: Bool
    let board: Board?
    let trip: Trip?
    // Optional so pre-migration receipts remain decodable. An empty set means
    // the ancestor had no files. A missing set means membership is unknown.
    let attachmentIDs: [UUID]?
    // Compare individual alias edits without persisting speaker names or
    // transcript content in the sync receipt.
    private let speakerNames: [UUID: [String: String]]?

    public var hasAttachmentMembership: Bool { attachmentIDs != nil }

    public init?(_ item: CloudLibraryItem) {
        guard case .note(let note) = item.restoringLegacyMetadata else { return nil }
        id = note.id
        isProtected = note.sealed != nil
        board = note.board
        trip = note.trip
        attachmentIDs = note.attachments.map(\.id)
        var names: [UUID: [String: String]] = [:]
        for draft in note.voiceRecordings ?? [] where note.sealed == nil {
            guard let analysis = draft.meetingAnalysis, !analysis.turns.isEmpty else { continue }
            var values: [String: String] = [:]
            for (key, name) in analysis.speakerNames {
                let speaker = Self.digest(key, scope: draft.attachmentID.uuidString)
                values[speaker] = Self.digest(name, scope: speaker)
            }
            names[draft.attachmentID] = values
        }
        speakerNames = names.isEmpty ? nil : names
    }

    private static func digest(_ value: String, scope: String) -> String {
        CloudLibraryItem.version(of: Data((scope + ":" + value).utf8))
    }

    func unchangedAlias(_ name: String?, for key: String, recording: UUID) -> Bool {
        guard let names = speakerNames?[recording] else { return false }
        let speaker = Self.digest(key, scope: recording.uuidString)
        return names[speaker] == name.map { Self.digest($0, scope: speaker) }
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
    /// The text winner can lack a new attachment from the other edit.
    /// A missing *ancestor* file, however, represents an intentional deletion.
    mutating func reconcileAttachments(from other: Note, ancestor: Set<UUID>) {
        let removed = ancestor.subtracting(other.attachments.map(\.id))
        for id in attachments.map(\.id) where removed.contains(id) {
            _ = NoteAttachmentRemoval(from: &self, id: id)
        }
        var retained = Set(attachments.map(\.id))
        let added = other.attachments.filter { !ancestor.contains($0.id) && retained.insert($0.id).inserted }
        let inline = added.contains { $0.isInline == true } ? NoteAttachmentReference.ids(in: body) : []
        for var file in added {
            // The original anchor is preserved in history. Keep the new file
            // accessible below the winning text if that text lacks the anchor.
            if file.isInline == true, !inline.contains(file.id) { file.isInline = false }
            attachments.append(file)
        }
        if let operations = other.voiceOperationIDs {
            var seen = Set(voiceOperationIDs ?? [])
            voiceOperationIDs = (voiceOperationIDs ?? []) + operations.filter { seen.insert($0).inserted }
        }
    }

    /// An older receipt lacks attachment membership. Keep files unique to
    /// the displaced edit in an archived copy rather than guessing which files
    /// to reinsert into the live note. Use a stable ID for retries and peers.
    func archivedAttachmentConflict() throws -> Note {
        var copy = self
        let digest = try CloudLibraryItem.note(self).version()
        var identity = Note(title: "Notrail.attachment-conflict.v1", body: digest)
        identity.id = id
        identity.modified = modified
        copy.id = NoteVersion.offlineSnapshot(of: identity).id
        copy.revision = 1
        copy.lastOpened = nil
        copy.pinned = false
        copy.pinnedAt = nil
        copy.folderPinID = nil
        copy.folderPinnedAt = nil
        copy.voiceOperationIDs = nil
        copy.apply(.archive, at: modified)
        return copy
    }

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
        try trip.mergePlans(from: alternative, base: ancestor)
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

private extension Trip {
    /// Replay a move on the stationary branch and ancestor before comparing
    /// days. Otherwise the source and destination can independently win or
    /// lose the same subtree (including its documents and place metadata).
    mutating func mergePlans(from alternative: Trip, base: Trip) throws {
        var dates = Set(days.keys).union(alternative.days.keys).union(base.days.keys)
        dates = dates.filter { days[$0] != base.days[$0] || alternative.days[$0] != base.days[$0] }
        var locations = dates.sorted().map(ItemLocation.day)
        if bookmarks != base.bookmarks || alternative.bookmarks != base.bookmarks { locations.append(.bookmarks) }
        if preparation != base.preparation || alternative.preparation != base.preparation { locations.append(.preparation) }

        typealias Plans = [ItemLocation: Day]
        func plans(_ trip: Trip) -> Plans {
            var result: Plans = [:]
            for location in locations {
                if case .day(let date) = location { result[location] = trip.days[date] }
                else { result[location] = trip.day(at: location) }
            }
            return result
        }
        var preferred = plans(self)
        var other = plans(alternative)
        var ancestor = plans(base)
        var movedFiles: [UUID: (target: ItemLocation, ids: Set<UUID>)] = [:]

        if locations.count > 1 {
            // Provisional IDs for equal Markdown titles can repeat across
            // days. Only follow unambiguous IDs, in parent-before-child order.
            func entries(_ plans: Plans) -> [(UUID, ItemLocation)] {
                locations.flatMap { location in
                    (plans[location]?.markdownChecklistItems ?? []).map { ($0.id, location) }
                }
            }
            func align(_ id: UUID, from source: ItemLocation, to target: ItemLocation,
                       copying edited: Day?, in plans: inout Plans) throws {
                guard source != target, var origin = plans[source],
                      origin.markdownChecklistItems.contains(where: { $0.id == id }) else { return }
                var destination = plans[target] ?? Day()
                let timed = if case .day = target { true } else { false }
                if var edited {
                    guard origin.removeChecklistItem(id),
                          edited.transferChecklistItem(id, to: &destination, matchTime: timed) else {
                        throw CloudNoteMergeConflict.missingStructuredBase
                    }
                } else if !origin.transferChecklistItem(id, to: &destination, matchTime: timed) {
                    throw CloudNoteMergeConflict.missingStructuredBase
                }
                plans[source] = origin
                plans[target] = destination
            }

            let original = entries(ancestor)
            let before = Dictionary(grouping: original, by: { $0.0 })
            let left = Dictionary(grouping: entries(preferred), by: { $0.0 })
            let right = Dictionary(grouping: entries(other), by: { $0.0 })
            for (id, start) in original {
                guard before[id]?.count == 1, left[id]?.count == 1, right[id]?.count == 1,
                      let first = left[id]?.first?.1, let second = right[id]?.first?.1,
                      first != start || second != start else { continue }
                let target = first != start ? first : second
                // A parent may already have moved this nested item.
                guard let originalItem = ancestor[start]?.markdownChecklistItems.first(where: { $0.id == id }) else {
                    continue
                }
                var edited: Day?
                for (location, plans) in [(first, preferred), (second, other)] where location != start {
                    guard let day = plans[location],
                          let moved = day.markdownChecklistItems.first(where: { $0.id == id }) else { continue }
                    let files = moved.attachmentIDs.subtracting(originalItem.attachmentIDs)
                    guard !files.isEmpty else { continue }
                    movedFiles[id] = (target, files.union(movedFiles[id]?.ids ?? []))
                    // Replay the edited subtree, including newly attached files,
                    // when the stationary device only changed the destination.
                    let stationary = first == start ? preferred : other
                    if (first == start || second == start), stationary[start] == ancestor[start] { edited = day }
                }
                try align(id, from: start, to: target, copying: edited, in: &ancestor)
                try align(id, from: first, to: target, copying: edited, in: &preferred)
                try align(id, from: second, to: target, copying: edited, in: &other)
            }
        }

        for location in locations {
            let result = Self.mergePlan(preferred[location], other[location], base: ancestor[location])
            switch location {
            case .day(let date): days[date] = result
            case .bookmarks: bookmarks = result ?? Day()
            case .preparation: preparation = result ?? Day()
            }
        }
        // If competing edits to the same moved subtree cannot be reconciled,
        // leave both records intact instead of orphaning a new document.
        for (id, files) in movedFiles {
            guard let item = day(at: files.target)?.markdownChecklistItems.first(where: { $0.id == id }),
                  files.ids.isSubset(of: item.attachmentIDs) else {
                throw CloudNoteMergeConflict.missingStructuredBase
            }
        }
    }

    // A move can include a time or resource edit. A checkoff of a different
    // item must not replace those changes, even when the checkoff is newer.
    private static func mergePlan(_ preferred: Day?, _ other: Day?, base: Day?) -> Day? {
        if preferred == base { return other }
        guard var left = preferred, var right = other, var common = base,
              right != common, left != right else { return preferred }
        let first = indexEntries(left.markdownChecklistItems)
        let second = indexEntries(right.markdownChecklistItems)
        for item in common.markdownChecklistItems {
            guard let a = first[item.id], let b = second[item.id], a.isCompleted != b.isCompleted else { continue }
            let value = !item.isCompleted
            guard common.setChecklistItem(item.id, isCompleted: value),
                  left.setChecklistItem(item.id, isCompleted: value),
                  right.setChecklistItem(item.id, isCompleted: value) else {
                return preferred
            }
        }
        return left == common ? right : left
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
