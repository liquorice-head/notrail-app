import Foundation

/// The only authored text a manual activity may publish is an explicit title,
/// a selected filename or an unfinished checklist item. Never use displayTitle here.
public struct NoteActivitySource: Sendable {
    public struct Row: Sendable {
        public let id: Int
        public let text: String
        public let reminder: Date?
    }

    public let title: String
    public let total: Int
    public let remaining: Int
    public let rows: [Row]

    public init?(_ note: Note) {
        guard note.isActive, note.sealed == nil else { return nil }
        title = note.titleInBody == true ? "" : note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var count = 0, left = 0
        var visible = [Row]()
        for block in MarkdownBlock.parse(note.body) {
            guard case .checklist(let done) = block.kind else { continue }
            let text = MarkdownPlainText.inline(block.text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { continue }
            count += 1
            if done { continue }
            left += 1
            if visible.count < 3 {
                visible.append(Row(id: block.id, text: text, reminder: block.checklistReminder?.date))
            }
        }
        total = count
        remaining = left
        rows = visible
    }

    public static func files(in note: Note) -> [Attachment] {
        guard note.isActive, note.sealed == nil else { return [] }
        guard note.attachments.contains(where: { $0.isInline == true }) else { return note.attachments }
        let linked = NoteAttachmentReference.ids(in: note.body)
        return note.attachments.filter { $0.isInline != true || linked.contains($0.id) }
    }

    /// A replay or a late tap must never check the next row after reordering.
    public static func completing(_ id: Int, revision: Int, in note: Note, legacySorting: Bool) -> Note? {
        guard note.revision == revision, let source = Self(note), source.rows.contains(where: { $0.id == id })
        else { return nil }
        let blocks = MarkdownBlock.parse(note.body)
        let title = note.titleInBody == true ? blocks.first(where: { $0.kind != .divider })?.id : nil
        guard let block = blocks.first(where: { $0.id == id }), case .checklist(false) = block.kind,
              let toggle = block.checklistToggle(in: note.body,
                  moveCompletedToEnd: note.moveCompletedChecklistItems ?? legacySorting, preservingRow: title)
        else { return nil }
        var result = note
        result.body = toggle.body
        return result
    }
}

public struct NoteActivityFileLink: Equatable, Sendable {
    public let noteID: UUID
    public let fileID: UUID

    public init(noteID: UUID, fileID: UUID) {
        self.noteID = noteID
        self.fileID = fileID
    }

    public var url: URL {
        URL(string: "notesprototype://live-file/\(noteID.uuidString)/\(fileID.uuidString)")!
    }

    public init?(url: URL) {
        let parts = url.pathComponents
        guard url.scheme == "notesprototype", url.host == "live-file", url.port == nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              parts.count == 3, let note = UUID(uuidString: parts[1]), let file = UUID(uuidString: parts[2])
        else { return nil }
        self.init(noteID: note, fileID: file)
    }
}
