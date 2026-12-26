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

    let meetingReceipts: [UUID: MeetingReceipt]?

    public var hasAttachmentMembership: Bool { attachmentIDs != nil }

    public init?(_ item: CloudLibraryItem) {
        guard case .note(let note) = item.restoringLegacyMetadata else { return nil }
        id = note.id
        isProtected = note.sealed != nil
        board = note.board
        trip = note.trip
        attachmentIDs = note.attachments.map(\.id)
        var names: [UUID: [String: String]] = [:]
        var meetings: [UUID: MeetingReceipt] = [:]
        for draft in note.voiceRecordings ?? [] where note.sealed == nil {
            guard let analysis = draft.meetingAnalysis, !analysis.turns.isEmpty else { continue }
            meetings[draft.attachmentID] = MeetingReceipt(analysis, recording: draft.attachmentID)
            var values: [String: String] = [:]
            for (key, name) in analysis.speakerNames {
                let speaker = Self.digest(key, scope: draft.attachmentID.uuidString)
                values[speaker] = Self.digest(name, scope: speaker)
            }
            names[draft.attachmentID] = values
        }
        meetingReceipts = meetings.isEmpty ? nil : meetings
        speakerNames = names.isEmpty ? nil : names
    }

    private static func digest(_ value: String, scope: String) -> String {
        CloudLibraryItem.version(of: Data((scope + ":" + value).utf8))
    }

    func hasAliasesReceipt(for recording: UUID) -> Bool { speakerNames?[recording] != nil }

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

    /// Only resolve competing edits when the common ancestor identifies an unambiguous result.
    func mergingStructuredConflict(from other: Note, base: CloudNoteMergeBase) throws -> Note? {
        var merged = self
        if let board, let alternative = other.board, let ancestor = base.board {
            let cards = try mergeEntries(board.cards, alternative.cards, base: ancestor.cards) { a, b, base in
                var card = a
                card.title = try mergeField(a.title, b.title, base.title)
                card.details = try mergeField(a.details, b.details, base.details)
                card.priority = try mergeField(a.priority, b.priority, base.priority)
                card.laneID = try mergeField(a.laneID, b.laneID, base.laneID)
                return card
            }
            var lanes = try mergeEntries(board.lanes, alternative.lanes, base: ancestor.lanes)
            // An offline move into a deleted lane makes that lane necessary again.
            var missing = Set(cards.map(\.laneID)).subtracting(lanes.map(\.id))
            for lane in board.lanes + alternative.lanes where missing.remove(lane.id) != nil {
                lanes.append(lane)
            }
            guard missing.isEmpty else { throw CloudNoteMergeConflict.missingStructuredBase }
            merged.board?.lanes = lanes
            merged.board?.cards = cards
            return merged
        }
        guard var trip, let alternative = other.trip, let ancestor = base.trip else { return nil }
        trip.destination = try mergeField(trip.destination, alternative.destination, ancestor.destination)
        trip.startDate = try mergeField(trip.startDate, alternative.startDate, ancestor.startDate)
        trip.endDate = try mergeField(trip.endDate, alternative.endDate, ancestor.endDate)
        try trip.mergePlans(from: alternative, base: ancestor)
        trip.cover = try mergeField(trip.cover, alternative.cover, ancestor.cover)
        var categoryNames: Set<String> = []
        trip.categories = try mergeEntries(trip.categories, alternative.categories, base: ancestor.categories).filter {
            categoryNames.insert(Trip.normalizedCategoryName($0.name)).inserted
        }
        trip.bookings = try mergeEntries(trip.bookings, alternative.bookings, base: ancestor.bookings,
                                         combine: Trip.Booking.merge)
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
                guard first == second || first == start || second == start else {
                    throw CloudNoteMergeConflict.missingStructuredBase
                }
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
            let result = try Self.mergePlan(preferred[location], other[location], base: ancestor[location])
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
    private static func mergePlan(_ preferred: Day?, _ other: Day?, base: Day?) throws -> Day? {
        if preferred == base { return other }
        if other == base || preferred == other { return preferred }
        guard var left = preferred, var right = other else { throw CloudNoteMergeConflict.missingStructuredBase }
        var common = base ?? Day()
        let first = indexEntries(left.markdownChecklistItems)
        let second = indexEntries(right.markdownChecklistItems)
        for item in common.markdownChecklistItems {
            guard let a = first[item.id], let b = second[item.id], a.isCompleted != b.isCompleted else { continue }
            let value = !item.isCompleted
            guard common.setChecklistItem(item.id, isCompleted: value),
                  left.setChecklistItem(item.id, isCompleted: value),
                  right.setChecklistItem(item.id, isCompleted: value) else {
                throw CloudNoteMergeConflict.missingStructuredBase
            }
        }
        if left == common { return right }
        if right == common || left == right { return left }
        var result = Day()
        result.checklist = try mergeEntries(left.checklist, right.checklist, base: common.checklist)
        result.places = try mergeEntries(left.places, right.places, base: common.places)
        if left.markdown == nil && right.markdown == nil { return result }

        let a = PlanSource(left), b = PlanSource(right), original = PlanSource(common)
        let preamble = try mergeField(a.prefix, b.prefix, original.prefix)
        let entries: [PlanBlock]
        // Renaming a Markdown-only entry can replace its provisional ID. Use
        // position only when neither side moved any of the original IDs.
        if a.aligned(with: original), b.aligned(with: original) {
            entries = try original.blocks.indices.map {
                try mergeField(a.blocks[$0], b.blocks[$0], original.blocks[$0])
            }
        } else {
            entries = try mergeEntries(a.blocks, b.blocks, base: original.blocks)
        }
        let blocks = try PlanBlock.inTreeOrder(entries)
        let source = (preamble + blocks.flatMap(\.lines)).joined(separator: "\n")
        result = Day(source: source, preserving: result, identities: nil)
        let items = result.markdownChecklistItems
        guard items.count == blocks.count else {
            throw CloudNoteMergeConflict.missingStructuredBase
        }
        var occurrences: [String: Int] = [:]
        var ids: [MarkdownItemID] = []
        let explicit = Set((left.markdownItemIDs ?? []).map(\.id) + (right.markdownItemIDs ?? []).map(\.id))
        for (item, block) in zip(items, blocks) {
            let occurrence = occurrences[item.titleSource, default: 0]
            occurrences[item.titleSource] = occurrence + 1
            guard explicit.contains(block.id) || item.id != block.id else { continue }
            ids.append(MarkdownItemID(title: item.titleSource, occurrence: occurrence, id: block.id))
        }
        result.markdownItemIDs = ids.isEmpty ? nil : ids
        guard PlanSource(result).blocks == blocks else {
            throw CloudNoteMergeConflict.missingStructuredBase
        }
        return result
    }

    private struct PlanBlock: Identifiable, Equatable {
        let id: UUID
        let parentID: UUID?
        let lines: [String]

        // Merge order applies among siblings. A child added on the stationary
        // branch must follow its own parent when another branch moves it.
        static func inTreeOrder(_ entries: [Self]) throws -> [Self] {
            guard Set(entries.map(\.id)).count == entries.count else {
                throw CloudNoteMergeConflict.missingStructuredBase
            }
            let children = Dictionary(grouping: entries, by: \.parentID)
            var pending = Array((children[nil] ?? []).reversed())
            var ordered: [Self] = []
            while let entry = pending.popLast() {
                ordered.append(entry)
                if let nested = children[entry.id] { pending.append(contentsOf: nested.reversed()) }
            }
            // A missing parent or a cycle would silently detach part of the plan.
            guard ordered.count == entries.count else { throw CloudNoteMergeConflict.missingStructuredBase }
            return ordered
        }
    }

    private struct PlanSource {
        let prefix: [String]
        let blocks: [PlanBlock]

        init(_ day: Day) {
            let items = day.markdownChecklistItems
            let lines = day.markdownSource.isEmpty ? [] : day.markdownSource.components(separatedBy: "\n")
            prefix = Array(lines.prefix(items.first?.line ?? lines.count))
            var ancestors: [(id: UUID, lastLine: Int)] = []
            blocks = items.indices.map { i in
                let item = items[i]
                while let ancestor = ancestors.last, ancestor.lastLine < item.line { ancestors.removeLast() }
                let parent = ancestors.last?.id
                ancestors.append((item.id, item.line + item.detailLines.count))
                let end = i + 1 < items.count ? items[i + 1].line : lines.count
                return PlanBlock(id: item.id, parentID: parent, lines: Array(lines[item.line..<end]))
            }
        }

        func aligned(with original: Self) -> Bool {
            guard blocks.count == original.blocks.count else { return false }
            let ids = Set(original.blocks.map(\.id))
            return zip(blocks, original.blocks).allSatisfy { $0.id == $1.id || !ids.contains($0.id) }
        }
    }
}

private extension Trip.Booking {
    static func merge(_ left: Self, _ right: Self, _ base: Self) throws -> Self {
        var result = left
        func reconcile<T: Equatable>(_ key: WritableKeyPath<Self, T>) throws {
            result[keyPath: key] = try mergeField(left[keyPath: key], right[keyPath: key], base[keyPath: key])
        }
        try reconcile(\.kind)
        try reconcile(\.title)
        try reconcile(\.startDate)
        try reconcile(\.endDate)
        try reconcile(\.startTime)
        try reconcile(\.endTime)
        try reconcile(\.origin)
        try reconcile(\.destination)
        try reconcile(\.address)
        try reconcile(\.reference)
        try reconcile(\.flightNumber)
        try reconcile(\.attachmentID)
        try reconcile(\.completedDocumentAttachmentID)
        if result.completedDocumentAttachmentID != result.attachmentID {
            result.completedDocumentAttachmentID = nil
        }
        try reconcile(\.categoryAssignment)
        try reconcile(\.serviceNumber)
        try reconcile(\.startTimeZoneIdentifier)
        try reconcile(\.endTimeZoneIdentifier)
        try reconcile(\.seat)
        return result
    }
}

private func mergeField<T: Equatable>(_ left: T, _ right: T, _ base: T) throws -> T {
    if left == base { return right }
    if right == base || left == right { return left }
    throw CloudNoteMergeConflict.missingStructuredBase
}

private func mergeEntries<Entry: Identifiable & Equatable>(
    _ preferred: [Entry], _ alternative: [Entry], base: [Entry],
    combine: (Entry, Entry, Entry) throws -> Entry = mergeField
) throws -> [Entry] {
    let left = indexEntries(preferred), right = indexEntries(alternative), original = indexEntries(base)
    let shared = Set(left.keys).intersection(right.keys).intersection(original.keys)
    let first = preferred.map(\.id).filter(shared.contains)
    let second = alternative.map(\.id).filter(shared.contains)
    let order = try mergeField(first, second, base.map(\.id).filter(shared.contains))
    // Use the branch that reordered surviving entries. Insert new entries
    // from the other branch before their next surviving anchor.
    let (primary, secondary) = order == first ? (preferred, alternative) : (alternative, preferred)
    var extras: [Entry.ID: [Entry]] = [:]
    var pending: [Entry] = []
    let known = Set(primary.map(\.id))
    for entry in secondary {
        if known.contains(entry.id) {
            extras[entry.id] = pending
            pending = []
        } else {
            pending.append(entry)
        }
    }
    var seen: Set<Entry.ID> = []
    let entries = primary.flatMap { (extras[$0.id] ?? []) + [$0] } + pending
    return try entries.compactMap { entry in
        let id = entry.id
        guard seen.insert(id).inserted else { return nil }
        if let a = left[id], let b = right[id], let common = original[id] {
            return try combine(a, b, common)
        }
        return try mergeField(left[id], right[id], original[id])
    }
}

private func indexEntries<Entry: Identifiable>(_ entries: [Entry]) -> [Entry.ID: Entry] {
    Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
}
