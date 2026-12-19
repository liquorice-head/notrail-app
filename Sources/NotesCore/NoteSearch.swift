import Foundation

/// The rendered search fields are independent of the current query. Preparing
/// them once avoids parsing every document again for each typed character.
public struct NoteSearchDocument: Sendable {
    private let fields: [String]?

    public init(note: Note) {
        guard note.isActive, note.sealed == nil else {
            fields = nil
            return
        }
        fields = [note.title, MarkdownPlainText.searchableDocument(note.body),
                  note.tags.joined(separator: " "), note.voice?.transcript ?? ""] +
            (note.voiceRecordings ?? []).flatMap(\.searchableRecordingFields) +
            note.attachments.flatMap { [$0.name, $0.recognizedText ?? ""] } +
            (note.board?.cards.flatMap { [$0.title, $0.details] } ?? []) + (note.trip?.searchableFields ?? [])
    }

    public func matches(_ query: String) -> Bool {
        guard let fields else { return false }
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            fields.contains { $0.localizedStandardContains(term) }
        }
    }
}

/// A bounded, in-memory cache. The key includes unsaved searchable content:
/// revision alone does not change until the editor's next disk save.
public struct NoteSearchIndex: Sendable {
    private struct Source: Equatable, Sendable {
        let body: String
        let fields: [String]

        init(_ note: Note) {
            body = note.body
            fields = [note.title, note.tags.joined(separator: " "), note.voice?.transcript ?? ""] +
                (note.voiceRecordings ?? []).flatMap(\.searchableRecordingFields) +
                note.attachments.flatMap { [$0.name, $0.recognizedText ?? ""] } +
                (note.board?.cards.flatMap { [$0.title, $0.details] } ?? []) + (note.trip?.searchableFields ?? [])
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.fields == rhs.fields,
                  lhs.body.utf8.count == rhs.body.utf8.count else { return false }
            // Canonically equivalent Markdown may contain different literal URL
            // destinations after percent encoding. Keep byte identity here;
            // ordinary String equality would conceal that source change.
            let contiguousComparison = lhs.body.utf8.withContiguousStorageIfAvailable { left in
                rhs.body.utf8.withContiguousStorageIfAvailable { right in
                    left.baseAddress == right.baseAddress || left.elementsEqual(right)
                }
            }
            if let equal = contiguousComparison ?? nil { return equal }
            return lhs.body.utf8.elementsEqual(rhs.body.utf8)
        }
    }

    private struct Entry: Sendable {
        let source: Source
        let document: NoteSearchDocument
    }

    private var entries: [UUID: Entry] = [:]
    private let capacity: Int
    var cachedDocumentCount: Int { entries.count }

    public init(notes: [Note] = [], capacity: Int = 4_096) {
        self.capacity = max(0, capacity)
        prepare(notes)
    }

    /// Call off the UI actor when reading a library from disk. Unchanged
    /// documents retain their parsed fields during periodic refreshes.
    public mutating func prepare(_ notes: [Note]) {
        let visibleIDs = Set(notes.lazy.filter { $0.isActive && $0.sealed == nil }.map(\.id))
        entries = entries.filter { visibleIDs.contains($0.key) }
        for note in notes where note.isActive && note.sealed == nil {
            let source = Source(note)
            if let entry = entries[note.id], entry.source == source {
                // Disk refresh creates new String storage. Retain the rendered
                // document while sharing the fresh snapshot's source buffer so
                // subsequent keystrokes can use the pointer identity fast path.
                entries[note.id] = Entry(source: source, document: entry.document)
                continue
            }
            guard entries[note.id] != nil || entries.count < capacity else { continue }
            entries[note.id] = Entry(source: source, document: NoteSearchDocument(note: note))
        }
    }

    public mutating func matches(_ note: Note, query: String) -> Bool {
        guard note.isActive, note.sealed == nil else {
            remove(note.id)
            return false
        }
        guard !query.allSatisfy(\.isWhitespace) else { return true }
        let source = Source(note)
        if let entry = entries[note.id], entry.source == source {
            return entry.document.matches(query)
        }
        let document = NoteSearchDocument(note: note)
        // Keep the prepared prefix of an oversized library instead of evicting
        // every entry in sequence on each full-library search.
        if entries[note.id] != nil || entries.count < capacity {
            entries[note.id] = Entry(source: source, document: document)
        }
        return document.matches(query)
    }

    public mutating func remove(_ id: UUID) { entries[id] = nil }
}

private extension VoiceDraft {
    var searchableRecordingFields: [String] {
        var fields = [transcript].compactMap { $0 }
        guard let analysis = meetingAnalysis else { return fields }
        fields += analysis.topics
        fields += analysis.decisions
        fields += analysis.speakerNames.values.sorted()
        for task in analysis.tasks {
            fields.append(task.title)
            if let owner = task.owner, Int(owner) == nil { fields.append(owner) }
            if let deadline = task.deadline { fields.append(deadline) }
        }
        return fields
    }
}
