import Foundation
import NotesCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Private companion data preserves the copied object's state, independently
/// of another note that may reference the same original attachment identifier.
@MainActor enum NoteClipboard {
    static let attachmentType = "com.liquorice.notrail.attachment-fragment"

    @discardableResult
    static func copyPlainText(_ text: String) -> Bool {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        return true
        #endif
    }

    struct Payload: Codable {
        let sourceNoteID: UUID
        let attachments: [Attachment]
    }

    struct Transfer {
        var markdown: String
        var attachments: [Attachment]
    }

    static func encode(markdown: String, sourceNoteID: UUID?, attachments: [Attachment]) -> Data? {
        guard let sourceNoteID else { return nil }
        let ids = NoteAttachmentReference.ids(in: markdown)
        let selected = attachments.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return nil }
        return try? JSONEncoder().encode(Payload(sourceNoteID: sourceNoteID, attachments: selected))
    }

    static func prepare(_ markdown: String, data: Data?, destination: Note,
                        sources: [Note], disk: LibraryDisk) -> Transfer {
        let payload = data.flatMap { try? JSONDecoder().decode(Payload.self, from: $0) }
        // Only a currently unprotected source can authorize reading its files.
        // The copied markup itself is a snapshot, not the source's later edits.
        let source = payload.flatMap { payload in sources.first { $0.id == payload.sourceNoteID && $0.sealed == nil } }
        let existing = Set(destination.attachments.map(\.id))
        var result = Transfer(markdown: markdown, attachments: [])
        var replacements: [UUID: UUID] = [:]
        var unavailable = Set<UUID>()
        for id in NoteAttachmentReference.ids(in: markdown) {
            if let copied = payload?.attachments.first(where: { $0.id == id }),
               source?.attachments.contains(where: { $0.id == id && $0.name == copied.name && $0.type == copied.type }) == true {
                var independent = copied
                independent.id = UUID()
                independent.isInline = true
                do {
                    // Attachment paths derive from UUID; copy the complete source
                    // file, never the downsampled display image/clipboard PNG.
                    try disk.saveAttachment(disk.attachmentURL(copied), as: independent)
                    result.attachments.append(independent)
                    replacements[id] = independent.id
                } catch { unavailable.insert(id) }
            } else if !existing.contains(id) { unavailable.insert(id) }
        }
        for block in MarkdownBlock.parse(markdown).reversed() {
            guard let id = NoteAttachmentReference.id(in: block.text), block.kind != .code, block.kind != .table else { continue }
            let replacement: String
            if let newID = replacements[id],
               let range = block.raw.range(of: "attachment:" + id.uuidString, options: [.caseInsensitive, .backwards]) {
                var raw = block.raw
                raw.replaceSubrange(range, with: "attachment:" + newID.uuidString)
                replacement = raw
            } else if unavailable.contains(id) {
                // Missing/protected originals degrade to a readable caption,
                // rather than saving an attachment anchor with no owned file.
                let label = NoteTextAttachment.caption(in: block.text)
                replacement = NoteInlineText.escaped(label.isEmpty ? "Attachment" : label)
            } else { continue }
            result.markdown = block.replacing(in: result.markdown, with: replacement)
        }
        return result
    }
}
