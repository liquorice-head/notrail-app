import Foundation
import NotesCore

enum NoteEditorFocus: Hashable { case title, markdown, block(Int), codeLanguage }

@MainActor
struct NoteEditHistory {
    enum Direction { case undo, redo }

    struct Text: Equatable {
        var title: String
        var body: String
        var automaticFrontMatterUpdated: String?
        var hiddenFrontMatterDates: [FrontMatterDateField]?
        var hasIncompleteFrontMatter: Bool?

        init(_ note: Note) {
            title = note.title
            body = note.body
            automaticFrontMatterUpdated = note.automaticFrontMatterUpdated
            hiddenFrontMatterDates = note.hiddenFrontMatterDates
            hasIncompleteFrontMatter = note.hasIncompleteFrontMatter
        }

        mutating func apply(_ edit: NoteFrontMatterEdit) {
            body = edit.body
            automaticFrontMatterUpdated = edit.automaticUpdated
            hiddenFrontMatterDates = edit.hiddenDates
            hasIncompleteFrontMatter = edit.incomplete
        }

        // Native selections use UTF-16 offsets. Canonically equivalent strings
        // can have different lengths, so history must preserve exact source text.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.title.utf8.elementsEqual(rhs.title.utf8)
                && lhs.body.utf8.elementsEqual(rhs.body.utf8)
                && lhs.automaticFrontMatterUpdated == rhs.automaticFrontMatterUpdated
                && lhs.hiddenFrontMatterDates == rhs.hiddenFrontMatterDates
                && lhs.hasIncompleteFrontMatter == rhs.hasIncompleteFrontMatter
        }
    }

    struct State {
        var text: Text
        var canvas: NoteCanvasEdit?
        var nativeSelection: NSRange? = nil
        // Source offsets include Markdown syntax; visual offsets do not.
        var markdownSelection: NSRange? = nil
        var tripDay: Trip.Day? = nil

        func hasSameContent(as other: Self) -> Bool {
            text == other.text && tripDay == other.tripDay
        }
    }

    struct AttachmentEdit {
        let isInsertion: Bool
        var snapshot: NoteAttachmentRemoval

        func removesAttachment(_ direction: Direction) -> Bool {
            switch direction {
            case .undo: isInsertion
            case .redo: !isInsertion
            }
        }
    }

    struct RecordingInsertion {
        let noteID: UUID
        let before: Text
        let after: Text
        let attachment: NoteAttachmentRemoval
    }

    struct Change {
        let before: State
        var after: State
        var attachmentEdits: [AttachmentEdit] = []
    }

    private var past: [Change] = []
    private var future: [Change] = []
    private var typing: (field: NoteEditorFocus, at: ContinuousClock.Instant)?

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func endTyping() { typing = nil }

    mutating func synchronize(with text: Text?, tripDay: Trip.Day? = nil) {
        if let current = past.last?.after ?? future.last?.before,
           current.text != text || current.tripDay != tripDay {
            self = Self()
        }
    }

    mutating func record(_ change: Change, field: NoteEditorFocus?) {
        guard !change.before.hasSameContent(as: change.after) || !change.attachmentEdits.isEmpty else { return }
        synchronize(with: change.before.text, tripDay: change.before.tripDay)
        let now = ContinuousClock.now
        if change.attachmentEdits.isEmpty, let field, let typing, field == typing.field, future.isEmpty, !past.isEmpty,
           typing.at.duration(to: now) < .seconds(1) {
            if past.last?.before.hasSameContent(as: change.after) == true {
                past.removeLast()
                endTyping()
                return
            }
            past[past.count - 1].after = change.after
        } else {
            past.append(change)
            if past.count > 50 { past.removeFirst() }
        }
        future.removeAll()
        typing = change.attachmentEdits.isEmpty ? field.map { ($0, now) } : nil
    }

    mutating func step(_ direction: Direction, from text: Text, tripDay: Trip.Day? = nil)
        -> (source: State, target: State, attachmentEdits: [AttachmentEdit])? {
        synchronize(with: text, tripDay: tripDay)
        endTyping()
        switch direction {
        case .undo:
            guard let change = past.popLast() else { return nil }
            future.append(change)
            return (change.after, change.before, change.attachmentEdits)
        case .redo:
            guard let change = future.popLast() else { return nil }
            past.append(change)
            return (change.before, change.after, change.attachmentEdits)
        }
    }

    /// Only files actually added by this edit belong to its undo step.
    /// Editing an existing Markdown anchor must not discard its underlying file.
    @discardableResult
    static func write(_ text: Text, to note: inout Note, addingAttachments: [Attachment] = []) -> [AttachmentEdit] {
        note.title = text.title
        note.body = text.body
        note.automaticFrontMatterUpdated = text.automaticFrontMatterUpdated
        note.hiddenFrontMatterDates = text.hiddenFrontMatterDates
        note.hasIncompleteFrontMatter = text.hasIncompleteFrontMatter
        guard !note.attachments.isEmpty || !addingAttachments.isEmpty else { return [] }
        let referenced = NoteAttachmentReference.ids(in: text.body)
        for index in note.attachments.indices where referenced.contains(note.attachments[index].id) {
            note.attachments[index].isInline = true
        }
        var existing = Set(note.attachments.map(\.id))
        var edits: [AttachmentEdit] = []
        for var attachment in addingAttachments where referenced.contains(attachment.id) {
            guard existing.insert(attachment.id).inserted else { continue }
            attachment.isInline = true
            note.attachments.append(attachment)
            if let snapshot = NoteAttachmentRemoval(snapshotOf: note, id: attachment.id) {
                edits.append(.init(isInsertion: true, snapshot: snapshot))
            }
        }
        return edits
    }

    mutating func applyAttachmentEdits(_ edits: [AttachmentEdit], for direction: Direction, to note: inout Note) {
        // Detach in reverse so repeated Undo and Redo retain the original order.
        // Refresh the snapshot because OCR or transcription may have finished.
        for index in edits.indices.reversed() where edits[index].removesAttachment(direction) {
            guard let snapshot = NoteAttachmentRemoval(from: &note, id: edits[index].snapshot.attachment.id) else { continue }
            switch direction {
            case .undo: future[future.count - 1].attachmentEdits[index].snapshot = snapshot
            case .redo: past[past.count - 1].attachmentEdits[index].snapshot = snapshot
            }
        }
        for edit in edits where !edit.removesAttachment(direction) {
            edit.snapshot.restore(to: &note)
        }
    }
}
