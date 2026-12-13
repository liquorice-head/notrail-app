import Foundation

/// Content that is currently visible in a note, excluding inline files retained for Undo.
public struct NoteListPreview: Sendable {
    public let attachments: [Attachment]
    public let text: String

    public init(note: Note) {
        guard note.sealed == nil else {
            attachments = []
            text = ""
            return
        }
        if note.attachments.contains(where: { $0.isInline == true }) {
            let referenced = NoteAttachmentReference.ids(in: note.body)
            attachments = note.attachments.filter { $0.isInline != true || referenced.contains($0.id) }
        } else {
            attachments = note.attachments
        }

        let prose = MarkdownFrontMatter.body(in: note.body)
        let lines = prose.split(whereSeparator: \.isNewline).filter { $0.trimmingCharacters(in: .whitespaces) != "***" }
        let content = note.titleInBody == true || note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? lines.dropFirst() : lines[...]
        let line = content.first { NoteAttachmentReference.id(in: MarkdownParagraphLayout.split(String($0)).text) == nil }
        text = line.map {
            String(MarkdownPlainText.inline(MarkdownBlock.removingEditorMetadata(fromSummaryLine: String($0))).prefix(170))
                .trimmingCharacters(in: CharacterSet(charactersIn: "#>*- "))
        } ?? ""
    }
}
