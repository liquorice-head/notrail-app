import Foundation
import NotesCore

enum NoteChecklistWidgetKind {
    static let checklist = "NotrailNoteChecklist"
}

struct NoteChecklistWidgetNote: Codable, Equatable, Identifiable, Sendable {
    static let maximumRows = 7

    struct Row: Codable, Equatable, Identifiable, Sendable {
        let id: Int
        let title: String
        let complete: Bool
        let reminder: Date?
    }

    let id: UUID
    let title: String
    let folder: String?
    let rows: [Row]
    let totalCount: Int
    let completedCount: Int

    static func isEligible(_ note: Note) -> Bool {
        note.isActive && note.sealed == nil && note.board == nil && note.trip == nil
    }

    init?(note: Note, title: String, folder: String? = nil) {
        guard Self.isEligible(note) else { return nil }

        id = note.id
        self.title = title
        self.folder = folder

        var rows: [Row] = []
        var totalCount = 0
        var completedCount = 0
        for block in MarkdownBlock.parse(note.body) {
            guard case .checklist(let complete) = block.kind else { continue }
            let text = MarkdownPlainText.inline(block.text)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { continue }

            totalCount += 1
            if complete { completedCount += 1 }
            if rows.count < Self.maximumRows {
                rows.append(Row(id: block.id, title: String(text.prefix(240)), complete: complete,
                                reminder: block.checklistReminder?.date))
            }
        }
        self.rows = rows
        self.totalCount = totalCount
        self.completedCount = completedCount
    }
}

struct NoteChecklistWidgetStore: Sendable {
    let root: URL

    static func shared() -> Self? {
        ShareInbox.shared().map {
            Self(root: $0.root.deletingLastPathComponent()
                .appending(component: "NoteChecklistWidgets", directoryHint: .isDirectory))
        }
    }

    func notes() throws -> [NoteChecklistWidgetNote] {
        do {
            return try JSONDecoder().decode([NoteChecklistWidgetNote].self, from: Data(contentsOf: snapshotURL))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    @discardableResult
    func publish(_ notes: [NoteChecklistWidgetNote]) throws -> Bool {
        guard (try? self.notes()) != notes else { return false }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        // The app publishes one atomic snapshot. The extension only reads it.
        try JSONEncoder().encode(notes).write(to: snapshotURL, options: options)
        return true
    }

    private var snapshotURL: URL { root.appending(component: "notes.json") }
}
