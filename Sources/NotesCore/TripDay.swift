import CryptoKit
import Foundation

extension Trip {
    public struct MarkdownChecklistItem: Identifiable, Sendable {
        public let id: UUID
        public let line: Int
        public let title: String
        public let isCompleted: Bool
        public let detailLines: [String]
        /// Source line numbers excluding nested checklist items and their subtrees.
        let directDetailLines: IndexSet
        let titleSource: String

        public var attachmentIDs: Set<UUID> {
            Day.attachmentReferences(in: "- [ ] " + titleSource)
                .union(Day.attachmentReferences(in: detailLines.joined(separator: "\n")))
        }
    }

    struct MarkdownItemID: Codable, Equatable, Sendable {
        let title: String
        let occurrence: Int
        let id: UUID
    }

    public static func markdownLink(_ title: String, url: URL) -> String {
        let label = title.components(separatedBy: .newlines).joined(separator: " ")
        return "[\(WebClipNote.markdownLiteral(label))](<\(url.absoluteString)>)"
    }
}

extension Trip.Day {
    /// New day plans use the authored Markdown, including an intentionally empty
    /// plan. Old plans have no body and project their stored entries on demand.
    public var markdownSource: String { markdown ?? legacyMarkdown }

    public var markdownChecklistItems: [Trip.MarkdownChecklistItem] {
        let source = markdownSource
        let lines = source.components(separatedBy: "\n")
        let identities = markdown == nil ? legacyItemIDs : markdownItemIDs ?? []
        let tasks = Self.checklistBlocks(in: source)
        return tasks.enumerated().map { index, task in
            let (block, occurrence) = task
            let identity = identities.first {
                $0.title == block.text && $0.occurrence == occurrence
            }
            let end = Self.detailEnd(after: block, lines: lines)
            let details = lines[(block.id + 1)..<end].map { $0.trimmingCharacters(in: .whitespaces) }
            var direct = IndexSet(integersIn: block.lines.upperBound..<end)
            for (child, _) in tasks.dropFirst(index + 1) {
                if child.id >= end { break }
                if direct.contains(child.id) {
                    direct.remove(integersIn: child.id..<Self.detailEnd(after: child, lines: lines))
                }
            }
            let completed = block.kind == .checklist(true)
            return Trip.MarkdownChecklistItem(
                id: identity?.id ?? Self.stableID(title: block.text, occurrence: occurrence),
                line: block.id, title: MarkdownPlainText.inline(block.text), isCompleted: completed,
                detailLines: details, directDetailLines: direct, titleSource: block.text
            )
        }
    }

    public var projectedChecklist: [Trip.ChecklistItem] {
        if markdown == nil { return checklist }
        let placeIDs = Set(places.map(\.id))
        return markdownChecklistItems.compactMap { item in
            guard !placeIDs.contains(item.id) else { return nil }
            return Trip.ChecklistItem(id: item.id, title: item.title, isCompleted: item.isCompleted)
        }
    }

    public var projectedPlaces: [Trip.Place] {
        if markdown == nil { return places }
        let activeIDs = Set(markdownChecklistItems.map(\.id))
        return places.filter { activeIDs.contains($0.id) }
    }

    var legacyProjection: Self {
        Self(checklist: projectedChecklist.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
             places: projectedPlaces.map(\.legacyProjection))
    }

    func mergingLegacyProjection(_ incoming: Self, allowsRemoval: Bool = true) -> Self {
        let projection = legacyProjection
        if incoming == projection { return self }
        if markdown == nil {
            let existingPlaces = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var revised = incoming
            revised.places = incoming.places.map { place in
                existingPlaces[place.id]?.mergingLegacyProjection(place) ?? place
            }
            return revised
        }

        var revised = self
        for task in incoming.checklist {
            if let previous = projection.checklist.first(where: { $0.id == task.id }) {
                if task.title != previous.title { revised.renameLegacyItem(task.id, title: task.title) }
                if task.isCompleted != previous.isCompleted {
                    revised.setChecklistItem(task.id, isCompleted: task.isCompleted)
                }
            } else {
                revised.appendChecklistItem(task)
            }
        }
        for place in incoming.places {
            if let previous = projection.places.first(where: { $0.id == place.id }) {
                if place.title != previous.title { revised.renameLegacyItem(place.id, title: place.title) }
                if let index = revised.places.firstIndex(where: { $0.id == place.id }) {
                    revised.places[index] = revised.places[index].mergingLegacyProjection(place)
                }
            } else {
                revised.appendPlace(place)
            }
        }
        if allowsRemoval {
            let retained = Set(incoming.checklist.map(\.id) + incoming.places.map(\.id))
            for id in Set(projection.checklist.map(\.id) + projection.places.map(\.id)).subtracting(retained) {
                revised.removeLegacyItemIfPlain(id)
            }
        }
        return revised
    }

    private mutating func renameLegacyItem(_ id: UUID, title: String) {
        let normalized = Self.normalizedLines(title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstLine = normalized.components(separatedBy: "\n").first else { return }
        _ = editChecklistItem(id, title: firstLine, resourceChanges: [:], appendedDetails: [])
    }

    private mutating func removeLegacyItemIfPlain(_ id: UUID) {
        guard let item = markdownChecklistItems.first(where: { $0.id == id }),
              item.detailLines.allSatisfy(\.isEmpty) else { return }
        var lines = editableLines
        lines.remove(at: item.line)
        guard install(lines, retaining: explicitItemIDs.subtracting([id])) else { return }
        checklist.removeAll { $0.id == id }
        places.removeAll { $0.id == id }
    }

    public var referencedAttachmentIDs: Set<UUID> { Self.attachmentReferences(in: markdownSource) }

    public func insertingAttachment(_ file: Attachment, at selection: NSRange) -> (source: String, caret: Int)? {
        guard let url = URL(string: "attachment:\(file.id.uuidString)") else { return nil }
        return insertingLink(file.name, url: url, at: selection)
    }

    /// Use the start of a native UTF-16 selection without replacing the selected text.
    /// The timeline needs a standalone paragraph, so never split an item from its resources.
    public func insertingLink(_ title: String, url: URL, at selection: NSRange) -> (source: String, caret: Int)? {
        let source = markdownSource
        guard selection.location >= 0, selection.location <= source.utf16.count,
              selection.length >= 0, selection.length <= source.utf16.count - selection.location,
              let range = Range(selection, in: source), NSRange(range, in: source) == selection,
              range.lowerBound.samePosition(in: source) != nil, range.upperBound.samePosition(in: source) != nil else { return nil }
        let link = Trip.markdownLink(title, url: url)
        let lines = source.components(separatedBy: "\n")
        var offsets = [0]
        for line in lines { offsets.append(offsets[offsets.count - 1] + line.utf16.count + 1) }
        let blocks = MarkdownBlock.parse(source)
        var candidates = [selection.location]
        if let header = MarkdownFrontMatter.parse(source), header.lineCount <= lines.count {
            candidates = [max(selection.location, offsets[header.lineCount] - 1)]
        }
        // Examine parent checklists before their nested entries. Plain prose can split at the caret.
        for block in blocks where offsets[block.id] < selection.location {
            let end: Int
            switch block.kind {
            case .checklist:
                end = Self.detailEnd(after: block, lines: lines)
            default:
                end = block.lines.upperBound
            }
            let start = offsets[block.id]
            let finish = offsets[end] - 1
            guard selection.location < finish || (block.kind == .code && selection.location == finish) else { continue }
            if block.kind == .paragraph {
                let split = String.Index(utf16Offset: selection.location - start, in: block.raw)
                // A rendered link or emphasis must survive the split unchanged.
                let prefix = block.raw[..<split]
                let suffix = block.raw[split...]
                let leftWord = prefix.reversed().prefix(while: { !$0.isWhitespace }).reversed()
                let rightWord = suffix.prefix(while: { !$0.isWhitespace })
                let word = String(leftWord) + rightWord
                let insideURL = !leftWord.isEmpty && !rightWord.isEmpty
                    && (word.contains("://") || word.contains("geo:"))
                if !insideURL {
                    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    if let original = try? AttributedString(markdown: block.raw, options: options),
                       let left = try? AttributedString(markdown: String(prefix), options: options),
                       let right = try? AttributedString(markdown: String(suffix), options: options),
                       left + right == original {
                        continue
                    }
                }
            }
            candidates = selection.location - start < finish - selection.location ? [start, finish] : [finish, start]
            break
        }

        let originals = markdownChecklistItems
        let expectedFiles = referencedAttachmentIDs.union(Self.attachmentReferences(in: link))
        for offset in candidates {
            let split = String.Index(utf16Offset: offset, in: source)
            let prefix = source[..<split]
            let suffix = source[split...]
            let left = prefix.isEmpty || prefix.hasSuffix("\n\n") ? "" : prefix.hasSuffix("\n") ? "\n" : "\n\n"
            let right = suffix.isEmpty || suffix.hasPrefix("\n\n") ? "" : suffix.hasPrefix("\n") ? "\n" : "\n\n"
            let before = String(prefix) + left + link
            var updated = self
            updated.markdown = before + right + String(suffix)
            let linkLine = (prefix + left).filter { $0 == "\n" }.count
            guard MarkdownBlock.parse(updated.markdownSource).contains(where: {
                $0.id == linkLine && $0.kind == .paragraph && $0.raw == link
            }), updated.referencedAttachmentIDs == expectedFiles,
                  updated.projectedPlaces == projectedPlaces,
                  updated.markdownChecklistItems.elementsEqual(originals, by: {
                      $0.id == $1.id && $0.titleSource == $1.titleSource && $0.detailLines == $1.detailLines
                  }) else { continue }
            return (updated.markdownSource, before.utf16.count)
        }
        return nil
    }

    var hasValidLegacyEntries: Bool {
        Set(checklist.map(\.id)).count == checklist.count
            && Set(places.map(\.id)).count == places.count
            && checklist.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && places.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    @discardableResult
    public mutating func removeChecklistItem(_ id: UUID) -> Bool {
        var discarded = Self()
        return transferChecklistItem(id, to: &discarded)
    }

    /// The timeline and day-to-day moves compare local clock times as HH:mm.
    public static func leadingTime(in titleMarkdown: String) -> String? {
        let title = MarkdownPlainText.inline(titleMarkdown).trimmingCharacters(in: .whitespaces)
        guard let clock = title.prefixMatch(of: #/(?:[01]?[0-9]|2[0-3]):[0-5][0-9](?![0-9])/#) else { return nil }
        let time = String(title[clock.range])
        return time.count == 4 ? "0" + time : time
    }

    /// The editor treats a separate leading clock as a field. Ranges, linked
    /// clocks and other free-form text are left in the authored title.
    public static func itemFields(_ title: String) -> (name: String, time: String?) {
        guard let prefix = title.prefixMatch(of: #/^(?:[01]?[0-9]|2[0-3]):[0-5][0-9][ \t]+/#),
              prefix.range.upperBound < title.endIndex else { return (title, nil) }
        let time = title[prefix.range].trimmingCharacters(in: .whitespaces)
        return (String(title[prefix.range.upperBound...]), time.count == 4 ? "0" + time : time)
    }

    public static func scheduledTitle(name: String, time: String?, original: String? = nil) -> String {
        if let original {
            let fields = itemFields(original)
            if fields.name == name, fields.time == time { return original }
        }
        guard let time, !time.isEmpty else { return name }
        return time + " " + name
    }

    /// Parse the same visible text used by the editor, but change only the
    /// clock token in the authored source, even inside emphasis or a link.
    private static func rescheduledSource(_ source: String, oldTitle: String, newTitle: String) -> String? {
        let old = itemFields(oldTitle)
        let new = itemFields(newTitle)
        guard old.name == new.name, old.time != new.time else { return nil }
        if old.time == nil, let time = new.time { return time + " " + source }
        guard let token = source.firstMatch(of: #/(?:[01]?[0-9]|2[0-3]):[0-5][0-9]/#),
              source[..<token.range.lowerBound].allSatisfy({ "*_~[!`".contains($0) }) else { return nil }
        var updated = source
        if let time = new.time {
            updated.replaceSubrange(token.range, with: time)
        } else {
            let end = source[token.range.upperBound...].drop(while: { $0.isWhitespace }).startIndex
            // An isolated linked clock would become an empty link. Fall back
            // to a separate resource row so the destination stays reachable.
            guard end != token.range.upperBound else { return nil }
            updated.removeSubrange(token.range.lowerBound..<end)
        }
        let result = itemFields(MarkdownPlainText.inline(updated))
        return result.name == new.name && result.time == new.time ? updated : nil
    }

    /// If a new title displaces a link, keep its destination with this item.
    /// Attachment markup is retained separately, including image references.
    private static func displacedLinks(in source: String) -> [String] {
        guard let text = try? AttributedString(markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return [] }
        var links: [String] = []
        for (link, range) in text.runs[\.link] {
            guard let link, link.scheme?.lowercased() != "attachment" else { continue }
            links.append(Trip.markdownLink(String(text[range].characters), url: link))
        }
        return links
    }

    private func insertionLine(for time: String) -> Int? {
        // Preserve manual ordering and never split an existing item's subtree.
        for (block, _) in Self.checklistBlocks(in: markdownSource) where Self.indentation(of: block.raw).isEmpty {
            if let start = Self.leadingTime(in: block.text), start > time { return block.id }
        }
        return nil
    }

    mutating func transferChecklistItem(_ id: UUID, to destination: inout Self, matchTime: Bool = false) -> Bool {
        var sourceLines = editableLines
        guard let block = markdownBlock(for: id, in: sourceLines) else { return false }
        let end = Self.detailEnd(after: block, lines: sourceLines.map(\.text))
        let range = block.id..<end
        let indent = String(Self.indentation(of: block.raw))
        let subtree = sourceLines[range].map { entry in
            var line = entry
            if line.text.hasPrefix(indent) { line.text.removeFirst(indent.count) }
            return line
        }
        let movedIDs = Set(subtree.compactMap(\.id))
        let destinationIDs = destination.explicitItemIDs
        var destinationLines = destination.markdownSource.isEmpty ? [] : destination.editableLines
        // Even an older provisional ID may already have been handed to a
        // client. Never reassign the destination's ID to the incoming item.
        guard movedIDs.isDisjoint(with: destinationLines.compactMap(\.id)) else { return false }
        if matchTime, let time = Self.leadingTime(in: block.text), let line = destination.insertionLine(for: time) {
            destinationLines.insert(contentsOf: subtree, at: line)
        } else {
            if let last = destinationLines.last, !last.text.isEmpty {
                destinationLines.append(.init(text: "", id: nil))
            }
            destinationLines.append(contentsOf: subtree)
        }
        sourceLines.removeSubrange(Self.removalRange(for: range, in: sourceLines))

        var revisedSource = self
        var revisedDestination = destination
        guard revisedSource.install(sourceLines, retaining: explicitItemIDs.subtracting(movedIDs)),
              revisedDestination.install(destinationLines, retaining: destinationIDs.union(movedIDs))
        else { return false }

        let movedTasks = checklist.filter { movedIDs.contains($0.id) }
        let movedPlaces = places.filter { movedIDs.contains($0.id) }
        revisedSource.checklist.removeAll { movedIDs.contains($0.id) }
        revisedSource.places.removeAll { movedIDs.contains($0.id) }
        revisedDestination.checklist.removeAll { movedIDs.contains($0.id) }
        revisedDestination.places.removeAll { movedIDs.contains($0.id) }
        revisedDestination.checklist += movedTasks
        revisedDestination.places += movedPlaces
        self = revisedSource
        destination = revisedDestination
        return true
    }

    public mutating func reorderChecklistItem(_ id: UUID, relativeTo targetID: UUID?, after: Bool) -> Bool {
        let current = editableLines
        guard let source = markdownBlock(for: id, in: current) else { return false }
        if id == targetID { return true }
        let text = current.map(\.text)
        let blocks = Self.checklistBlocks(in: markdownSource).map { $0.0 }
        let indent = Self.indentation(of: source.raw)
        func parent(of block: MarkdownBlock) -> Int? {
            blocks.last { candidate in
                candidate.id < block.id && Self.indentation(of: candidate.raw).count < indent.count
                    && Self.detailEnd(after: candidate, lines: text) > block.id
            }?.id
        }
        let owner = parent(of: source)
        let siblings = blocks.filter { Self.indentation(of: $0.raw) == indent && parent(of: $0) == owner }
        let target: MarkdownBlock
        let insertAfter: Bool
        if let targetID {
            guard let sibling = siblings.first(where: { current[$0.id].id == targetID }) else { return false }
            target = sibling
            insertAfter = after
        } else {
            guard let last = siblings.last, last.id != source.id else { return true }
            target = last
            insertAfter = true
        }
        // Keep Markdown separators (including whitespace-only lines) and
        // surrounding paragraphs in place. Reorder whole sibling subtrees.
        guard let from = siblings.firstIndex(where: { $0.id == source.id }),
              let to = siblings.firstIndex(where: { $0.id == target.id }) else { return false }
        let destination = to + (insertAfter ? 1 : 0) - (from < to ? 1 : 0)
        if destination == from { return true }
        let ranges = siblings.map { $0.id..<Self.detailEnd(after: $0, lines: text) }
        var reordered = ranges
        let moved = reordered.remove(at: from)
        reordered.insert(moved, at: destination)
        var updated: [EditableLine] = []
        var cursor = 0
        for (slot, replacement) in zip(ranges, reordered) {
            updated.append(contentsOf: current[cursor..<slot.lowerBound])
            updated.append(contentsOf: current[replacement])
            cursor = slot.upperBound
        }
        updated.append(contentsOf: current[cursor...])
        return install(updated, retaining: explicitItemIDs)
    }

    /// Remove only whitespace between items. Do not consume a paragraph
    /// break next to authored prose or a document's trailing newline.
    private static func removalRange(for range: Range<Int>, in lines: [EditableLine]) -> Range<Int> {
        let end = range.upperBound
        var next = end
        while next < lines.count, lines[next].text.allSatisfy(\.isWhitespace) { next += 1 }
        if next < lines.count, lines[next].id != nil { return range.lowerBound..<next }
        var start = range.lowerBound
        while start > 0, lines[start - 1].text.allSatisfy(\.isWhitespace) { start -= 1 }
        if start < range.lowerBound, let earlier = lines[..<start].lastIndex(where: { $0.id != nil }) {
            let indent = indentation(of: lines[earlier].text).count
            if lines[(earlier + 1)..<start].allSatisfy({
                $0.text.allSatisfy(\.isWhitespace) || indentation(of: $0.text).count > indent
            }) { return start..<end }
        }
        return range
    }

    private struct EditableLine {
        var text: String
        var id: UUID?
    }

    private var explicitItemIDs: Set<UUID> {
        Set((markdown == nil ? legacyItemIDs : markdownItemIDs ?? []).map(\.id))
    }

    /// Bind new manual Markdown entries only at save time. During editing the
    /// same source must yield the same ID for the item sheet and drag controls.
    mutating func commitDraftIDs(replacing base: Self) -> [UUID: UUID] {
        guard let markdown, markdown != base.markdownSource else { return [:] }
        let existing = Set(base.markdownChecklistItems.map(\.id))
        let explicit = explicitItemIDs
        var assigned: [UUID: UUID] = [:]
        var identities: [Trip.MarkdownItemID] = []
        for (item, block) in zip(markdownChecklistItems, Self.checklistBlocks(in: markdown)) {
            guard !existing.contains(item.id) else { continue }
            // A draft rename or reorder can put the provisional v8 hash from
            // stableID into the lookup table before the first save. Structured
            // additions use random UUIDs and keep their caller-provided IDs.
            if explicit.contains(item.id) {
                guard item.id.uuid.6 >> 4 == 8, !places.contains(where: { $0.id == item.id }),
                      !checklist.contains(where: { $0.id == item.id }) else { continue }
            }
            let id = UUID()
            assigned[item.id] = id
            identities.append(.init(title: item.titleSource, occurrence: block.1, id: id))
        }
        if !assigned.isEmpty {
            markdownItemIDs = (markdownItemIDs ?? []).filter { assigned[$0.id] == nil } + identities
        }
        return assigned
    }

    private var editableLines: [EditableLine] {
        let ids = Dictionary(uniqueKeysWithValues: markdownChecklistItems.map { ($0.line, $0.id) })
        return markdownSource.components(separatedBy: "\n").enumerated().map {
            EditableLine(text: $0.element, id: ids[$0.offset])
        }
    }

    private func markdownBlock(for id: UUID, in lines: [EditableLine]) -> MarkdownBlock? {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return nil }
        return Self.checklistBlocks(in: markdownSource).first(where: { $0.0.id == index })?.0
    }

    /// Reassociate IDs by line after a structural edit, including duplicate titles.
    private mutating func install(_ lines: [EditableLine], retaining explicitIDs: Set<UUID>) -> Bool {
        let source = lines.map(\.text).joined(separator: "\n")
        let blocks = Self.checklistBlocks(in: source)
        guard Set(blocks.map { $0.0.id }) == Set(lines.indices.filter { lines[$0].id != nil }) else { return false }
        let identities = blocks.compactMap { block, occurrence -> Trip.MarkdownItemID? in
            guard let id = lines[block.id].id,
                  explicitIDs.contains(id) || Self.stableID(title: block.text, occurrence: occurrence) != id
            else { return nil }
            return Trip.MarkdownItemID(title: block.text, occurrence: occurrence, id: id)
        }
        self = Self(source: source, preserving: self, identities: identities.isEmpty ? nil : identities)
        return true
    }

    @discardableResult
    public mutating func appendChecklistItem(_ item: Trip.ChecklistItem) -> Bool {
        if let previous = markdownChecklistItems.first(where: { $0.id == item.id }) {
            return previous.title == Self.literalLines(item.title).first.map(MarkdownPlainText.inline)
        }
        return appendEntry(id: item.id, source: Self.checklistSource(for: item))
    }

    @discardableResult
    public mutating func appendPlace(_ place: Trip.Place) -> Bool {
        appendPlace(place, coordinateOrigin: nil)
    }

    mutating func appendPlace(_ place: Trip.Place, coordinateOrigin: Trip.MapLinkOrigin?) -> Bool {
        if let previous = projectedPlaces.first(where: { $0.id == place.id }) { return previous == place }
        guard !markdownChecklistItems.contains(where: { $0.id == place.id }),
              appendEntry(id: place.id, source: Self.placeSource(for: place, coordinateOrigin: coordinateOrigin)) else { return false }
        places.removeAll { $0.id == place.id }
        places.append(place)
        return true
    }

    @discardableResult
    public mutating func setChecklistItem(_ id: UUID, isCompleted: Bool) -> Bool {
        guard let item = markdownChecklistItems.first(where: { $0.id == id }) else { return false }
        if item.isCompleted == isCompleted { return true }
        let source = markdownSource
        guard let block = MarkdownBlock.parse(source).first(where: { $0.id == item.line }),
              let update = block.checklistToggle(in: source, moveCompletedToEnd: false) else { return false }
        markdown = update.body
        return true
    }

    /// Insert child Markdown before the next sibling, anchored to a checklist ID.
    @discardableResult
    public mutating func appendChecklistDetail(_ text: String, to id: UUID) -> Bool {
        let detail = Self.normalizedLines(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty,
              let item = markdownChecklistItems.first(where: { $0.id == id }) else { return false }
        let detailLines = detail.components(separatedBy: "\n")
        let comparison = detailLines.map { $0.trimmingCharacters(in: .whitespaces) }
        if item.detailLines.indices.contains(where: { item.detailLines.dropFirst($0).starts(with: comparison) }) {
            return true
        }
        let source = markdownSource
        guard let block = MarkdownBlock.parse(source).first(where: { $0.id == item.line }) else { return false }
        var lines = source.components(separatedBy: "\n")
        let start = Self.detailEnd(after: block, lines: lines)
        let indent = String(Self.indentation(of: block.raw)) + "  "
        lines.insert(contentsOf: [""] + detailLines.map { $0.isEmpty ? "" : indent + $0 }, at: start)
        markdown = lines.joined(separator: "\n")
        return true
    }

    /// Returns paragraph lines owned by the item for inspection as standalone resources.
    public func editableChecklistResourceLines(for id: UUID) -> [Int: String] {
        checklistResourceLayout(for: id)?.paragraphs ?? [:]
    }

    /// Replaces or removes individual resource lines while retaining the surrounding plan and item IDs.
    @discardableResult
    public mutating func editChecklistItem(_ id: UUID, title: String, resourceChanges: [Int: String],
                                           appendedDetails: [String]) -> Bool {
        guard let layout = checklistResourceLayout(for: id),
              resourceChanges.keys.allSatisfy({ layout.paragraphs[$0] != nil }),
              let item = markdownChecklistItems.first(where: { $0.id == id }) else { return false }
        let label = Self.normalizedLines(title).components(separatedBy: "\n").joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty || label == item.title else { return false }
        guard resourceChanges.values.allSatisfy({ !$0.contains(where: \.isNewline) }),
              appendedDetails.allSatisfy({ !$0.contains(where: \.isNewline) }) else { return false }

        var lines = editableLines
        var retainedDetails: [String] = []
        let titleChanged = label != item.title
        if titleChanged {
            let original = lines[item.line].text
            let plain = MarkdownParagraphLayout.split(original).text
            guard let markerEnd = plain.firstIndex(of: "]") else { return false }
            let titleSource = item.titleSource.trimmingCharacters(in: .whitespaces)
            let attachments = NoteAttachmentReference.matches(in: titleSource)
            let title: String
            if let scheduled = Self.rescheduledSource(titleSource, oldTitle: item.title, newTitle: label) {
                title = scheduled
            } else if attachments.count == 1, let attachment = attachments.first,
               attachment.range == titleSource.startIndex..<titleSource.endIndex {
                title = titleSource[..<attachment.label.lowerBound] + WebClipNote.markdownLiteral(label)
                    + titleSource[attachment.label.upperBound...]
            } else {
                // Carry inline files into the item's resource lines when its title is replaced.
                let recognized = Set(attachments.map(\.id))
                guard Self.attachmentReferences(in: "- [ ] " + titleSource).isSubset(of: recognized) else {
                    return false
                }
                retainedDetails = attachments.map { String(titleSource[$0.range]) } + Self.displacedLinks(in: titleSource)
                title = WebClipNote.markdownLiteral(label)
            }
            lines[item.line].text = String(plain[...markerEnd]) + " " + title
                + String(original.dropFirst(plain.count))
        }

        var insertion = layout.insertion
        for index in resourceChanges.keys.sorted(by: >) {
            guard let replacement = resourceChanges[index]?.trimmingCharacters(in: .whitespaces),
                  replacement != layout.paragraphs[index] else { continue }
            if replacement.isEmpty {
                lines.remove(at: index)
                if index < insertion { insertion -= 1 }
            } else {
                let original = lines[index].text
                let plain = MarkdownParagraphLayout.split(original).text
                lines[index].text = String(Self.indentation(of: original)) + replacement
                    + String(original.dropFirst(plain.count))
            }
        }

        let indent = String(Self.indentation(of: lines[item.line].text)) + "  "
        let details = retainedDetails + appendedDetails.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !details.isEmpty {
            lines.insert(contentsOf: details.map { EditableLine(text: indent + $0, id: nil) }, at: insertion)
        }

        guard !lines.map(\.text).joined(separator: "\n").utf8.elementsEqual(markdownSource.utf8) else { return true }
        guard install(lines, retaining: explicitItemIDs) else { return false }
        if let placeIndex = places.firstIndex(where: { $0.id == id }) {
            if titleChanged { places[placeIndex].title = label }
            let previous = Self.resourceURLs(in: layout.paragraphs)
            let current = Self.resourceURLs(in: editableChecklistResourceLines(for: id))
            let previousLinks = previous.filter { $0.scheme?.lowercased() != "geo" }
            let links = current.filter { $0.scheme?.lowercased() != "geo" }
            if previousLinks != links, !links.contains(where: { $0 == places[placeIndex].url }) {
                places[placeIndex].url = links.first
            }
            let previousCoordinates = previous.compactMap(Trip.Coordinate.init(geoURL:))
            let coordinates = current.compactMap(Trip.Coordinate.init(geoURL:))
            if previousCoordinates != coordinates, !coordinates.contains(where: { $0 == places[placeIndex].coordinate }) {
                places[placeIndex].coordinate = coordinates.first
            }
        }
        return true
    }

    private func checklistResourceLayout(for id: UUID) -> (paragraphs: [Int: String], insertion: Int)? {
        guard let item = markdownChecklistItems.first(where: { $0.id == id }) else { return nil }
        let source = markdownSource
        let blocks = MarkdownBlock.parse(source)
        guard let owner = blocks.first(where: { $0.id == item.line }) else { return nil }
        let lines = source.components(separatedBy: "\n")
        let end = Self.detailEnd(after: owner, lines: lines)
        var paragraphs: [Int: String] = [:]
        var insertion = end
        for block in blocks where block.id > owner.id && block.id < end {
            if case .checklist = block.kind {
                insertion = min(insertion, block.id)
            } else if block.kind == .paragraph {
                // One paragraph can contain both a child's detail and a dedented parent resource.
                for index in block.lines where item.directDetailLines.contains(index) {
                    let line = MarkdownParagraphLayout.split(lines[index]).text.trimmingCharacters(in: .whitespaces)
                    paragraphs[index] = line
                }
            }
        }
        return (paragraphs, insertion)
    }

    private static func resourceURLs(in paragraphs: [Int: String]) -> [URL] {
        paragraphs.sorted(by: { $0.key < $1.key }).compactMap { _, line in
            guard let rendered = try? AttributedString(markdown: line,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
                  rendered.runs.count == 1, let url = rendered.runs.first?.link,
                  let scheme = url.scheme?.lowercased(), ["http", "https", "tel", "mailto", "geo"].contains(scheme) else { return nil }
            return url
        }
    }

    /// Assign permanent identities before handing a newly authored list to a
    /// client. Unsaved editor previews can still derive the same IDs on each read.
    public mutating func replaceMarkdown(_ source: String) {
        guard source != markdownSource else { return }
        let previous = markdown
        self = Self(source: source, preserving: self, identities: markdownItemIDs)
        reconcileMarkdownItemIDs(previous: previous, committing: true)
    }

    mutating func reconcileMarkdownItemIDs(previous: String?, committing: Bool = false) {
        guard markdown != nil else {
            markdownItemIDs = nil
            return
        }
        let old = Self(source: previous, preserving: self, identities: markdownItemIDs)
        markdownItemIDs = nil
        if !committing && old.markdownSource.isEmpty { return }
        let originals = old.markdownChecklistItems
        let items = markdownChecklistItems
        var remaining = IndexSet(integersIn: originals.indices)
        var matches: [Int: Int] = [:]

        // Match intact blocks before looking at changed blocks. A deleted or
        // reordered sibling with the same title must not steal another's ID.
        func match(_ equivalent: (Trip.MarkdownChecklistItem, Trip.MarkdownChecklistItem) -> Bool) {
            for index in items.indices where matches[index] == nil {
                guard let prior = remaining.first(where: { equivalent(originals[$0], items[index]) }) else { continue }
                matches[index] = prior
                remaining.remove(prior)
            }
        }
        // Leave identical siblings in place if a single detail was added to
        // one of them. A first-match lookup would give its ID to the other.
        func unchanged(_ prior: Trip.MarkdownChecklistItem, _ item: Trip.MarkdownChecklistItem) -> Bool {
            prior.titleSource == item.titleSource && prior.detailLines == item.detailLines
                && prior.isCompleted == item.isCompleted
        }
        for index in items.indices where originals.indices.contains(index) && unchanged(originals[index], items[index]) {
            matches[index] = index
            remaining.remove(index)
        }
        match(unchanged)
        match { $0.titleSource == $1.titleSource && $0.detailLines == $1.detailLines }

        // Unique names survive an exchange of addresses. With repeated names
        // first look for a resource that identifies just one surviving block.
        func matchUnique(_ equivalent: (Int, Int) -> Bool) {
            let unmatched = items.indices.filter { matches[$0] == nil }
            for index in unmatched {
                let candidates = remaining.filter { equivalent($0, index) }
                guard candidates.count == 1, let prior = candidates.first,
                      !unmatched.contains(where: { $0 != index && equivalent(prior, $0) }) else { continue }
                matches[index] = prior
                remaining.remove(prior)
            }
        }
        matchUnique { originals[$0].titleSource == items[$1].titleSource }
        if !remaining.isEmpty && matches.count < items.count {
            func resources(_ item: Trip.MarkdownChecklistItem) -> Set<URL> {
                var paragraphs: [Int: String] = [:]
                for (index, line) in item.detailLines.enumerated()
                    where item.directDetailLines.contains(item.line + 1 + index) && line.contains("](") {
                    paragraphs[index] = line
                }
                return Set(Self.resourceURLs(in: paragraphs))
            }
            let originalLinks = originals.map(resources)
            let revisedLinks = items.map(resources)
            matchUnique { !originalLinks[$0].isDisjoint(with: revisedLinks[$1]) }
            matchUnique { !originals[$0].detailLines.isEmpty && originals[$0].detailLines == items[$1].detailLines }
            if originals.count == items.count {
                match { $0.titleSource == $1.titleSource }
            }
        }
        // A single place can be renamed and its plain address edited together.
        // Do not infer a replacement across unrelated insertions and deletions.
        if remaining.count == 1, items.count == matches.count + 1 {
            matchUnique { originalIndex, index in
                guard index == originalIndex else { return false }
                let prior = originals[originalIndex], item = items[index]
                if prior.detailLines == item.detailLines { return true }
                guard let place = old.places.first(where: { $0.id == prior.id }), !place.address.isEmpty else {
                    return false
                }
                let lines = Self.literalLines(place.address)
                return prior.detailLines.starts(with: lines) && prior.detailLines.count == item.detailLines.count
                    && prior.detailLines.dropFirst(lines.count) == item.detailLines.dropFirst(lines.count)
                    && item.detailLines.prefix(lines.count).allSatisfy(Self.isAddressLine)
            }
        }

        let explicit = old.explicitItemIDs
        let reserved = Set(originals.map(\.id))
        var occurrences: [String: Int] = [:]
        var identities: [Trip.MarkdownItemID] = []
        var used: Set<UUID> = []
        for (index, item) in items.enumerated() {
            let occurrence = occurrences[item.titleSource, default: 0]
            occurrences[item.titleSource] = occurrence + 1
            let prior = matches[index].map { originals[$0] }
            var id = prior?.id ?? item.id
            if prior == nil && committing {
                id = UUID()
            } else if prior == nil || used.contains(id) {
                // A provisional ID may still belong to a later, retained sibling.
                var suffix = occurrence
                while reserved.contains(id) || used.contains(id) {
                    suffix += 1
                    id = Self.stableID(title: item.titleSource, occurrence: suffix)
                }
            }
            used.insert(id)
            if explicit.contains(id) || id != item.id {
                identities.append(.init(title: item.titleSource, occurrence: occurrence, id: id))
            }
            guard let prior, let placeIndex = places.firstIndex(where: { $0.id == prior.id }) else { continue }
            places[placeIndex].applyMarkdownEdit(from: prior, to: item)
        }
        markdownItemIDs = identities.isEmpty ? nil : identities
    }

    /// Only replace an address represented by the item's original leading
    /// lines. Other paragraphs, linked resources and nested tasks are separate.
    static func editedAddress(_ address: String, from prior: Trip.MarkdownChecklistItem,
                              to item: Trip.MarkdownChecklistItem) -> String {
        let lines = literalLines(address)
        guard !address.isEmpty, prior.detailLines.starts(with: lines),
              !item.detailLines.starts(with: lines) else { return address }
        let changed = item.detailLines.prefix(while: isAddressLine)
        return changed.map(MarkdownPlainText.inline).joined(separator: "\n")
    }

    private static func isAddressLine(_ line: String) -> Bool {
        !line.isEmpty && !line.hasPrefix("- [") && !line.contains("](")
    }

    private var legacyMarkdown: String {
        let locations = places.map { Self.placeSource(for: $0) }
        let tasks = checklist.map(Self.checklistSource)
        return (locations + tasks).joined(separator: "\n")
    }

    private var legacyItemIDs: [Trip.MarkdownItemID] {
        let identifiers = places.map(\.id) + checklist.map(\.id)
        return zip(Self.checklistBlocks(in: legacyMarkdown), identifiers).map { entry, id in
            Trip.MarkdownItemID(title: entry.0.text, occurrence: entry.1, id: id)
        }
    }

    private mutating func appendEntry(id: UUID, source: String) -> Bool {
        let original = markdownSource
        let separator = original.isEmpty || original.hasSuffix("\n\n") ? ""
            : original.hasSuffix("\n") ? "\n" : "\n\n"
        let updated = original + separator + source
        guard let (block, occurrence) = Self.checklistBlocks(in: updated).last,
              block.id >= (original + separator).components(separatedBy: "\n").count - 1,
              !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let retained = markdown == nil ? legacyItemIDs : markdownItemIDs ?? []
        self = Self(source: updated, preserving: self, identities: retained + [
            Trip.MarkdownItemID(title: block.text, occurrence: occurrence, id: id)
        ])
        return true
    }

    private static func checklistSource(for item: Trip.ChecklistItem) -> String {
        let lines = literalLines(item.title)
        let marker = item.isCompleted ? "- [x] " : "- [ ] "
        return ([marker + (lines.first ?? "")] + lines.dropFirst().map { "  " + $0 }).joined(separator: "\n")
    }

    private static func placeSource(for place: Trip.Place, coordinateOrigin: Trip.MapLinkOrigin? = nil) -> String {
        var source = checklistSource(for: Trip.ChecklistItem(id: place.id, title: place.title))
        if !place.address.isEmpty {
            source += "\n" + literalLines(place.address).map { "  " + $0 }.joined(separator: "\n")
        }
        if let url = place.url { source += "\n\n  " + Trip.markdownLink(url.absoluteString, url: url) }
        if let coordinate = place.coordinate {
            let label = coordinate.url.absoluteString
            source += "\n\n  " + (coordinateOrigin?.markdownLink(label, coordinate: coordinate)
                                  ?? Trip.markdownLink(label, url: coordinate.url))
        }
        return source
    }

    private static func literalLines(_ value: String) -> [String] {
        normalizedLines(value).trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n").map(WebClipNote.markdownLiteral)
    }

    private static func normalizedLines(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func checklistBlocks(in source: String) -> [(MarkdownBlock, Int)] {
        var occurrences: [String: Int] = [:]
        return MarkdownBlock.parse(source).compactMap { block in
            guard case .checklist = block.kind else { return nil }
            let occurrence = occurrences[block.text, default: 0]
            occurrences[block.text] = occurrence + 1
            return (block, occurrence)
        }
    }

    private static func indentation(of line: String) -> Substring {
        line.prefix { $0 == " " || $0 == "\t" }
    }

    private static func detailEnd(after block: MarkdownBlock, lines: [String]) -> Int {
        let parentIndent = indentation(of: block.raw).count
        var end = block.id + 1
        for index in end..<lines.count {
            let line = lines[index]
            if line.allSatisfy(\.isWhitespace) { continue }
            guard indentation(of: line).count > parentIndent else { break }
            end = index + 1
        }
        return end
    }

    private static func stableID(title: String, occurrence: Int) -> UUID {
        let source = "notrail.trip.markdown-checklist.\(occurrence).\(title)"
        var bytes = Array(SHA256.hash(data: Data(source.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func attachmentReferences(in source: String) -> Set<UUID> {
        var ids: Set<UUID> = []
        for block in MarkdownBlock.parse(source) where block.kind != .code {
            ids.formUnion(NoteAttachmentReference.matches(in: block.text).map(\.id))
            guard let parsed = try? AttributedString(markdown: block.text,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { continue }
            for run in parsed.runs {
                guard let link = run.link, link.scheme?.lowercased() == "attachment",
                      let id = UUID(uuidString: String(link.absoluteString.dropFirst("attachment:".count))) else { continue }
                ids.insert(id)
            }
        }
        return ids
    }
}

extension Trip.Place {
    mutating func applyMarkdownEdit(from prior: Trip.MarkdownChecklistItem, to item: Trip.MarkdownChecklistItem) {
        if prior.title != item.title { title = item.title }
        address = Trip.Day.editedAddress(address, from: prior, to: item)
    }
}
