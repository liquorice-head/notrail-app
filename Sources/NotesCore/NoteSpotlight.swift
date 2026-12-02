import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Metadata for system search, separate from the compact preview in the library.
public enum NoteSpotlight {
    public static func item(for note: Note, title: String, fallbackDescription: String,
                            folder: Folder? = nil) -> CSSearchableItem? {
        guard note.isActive, note.sealed == nil else { return nil }

        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = title
        attributes.displayName = title

        var lines = MarkdownBlock.parse(note.body).filter { $0.kind != .divider }.flatMap { block in
            block.text.components(separatedBy: .newlines).map { line in
                block.kind == .code ? line : plainText(line)
            }
        }.map(compactWhitespace).filter { !$0.isEmpty }
        // An implicit title is the first body line. Explicit titles can also be
        // repeated as an imported Markdown heading; show the content after it.
        let plainTitle = compactWhitespace(plainText(title))
        if let first = lines.first, !plainTitle.isEmpty,
           note.titleInBody == true || first == plainTitle || (note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && first.hasPrefix(plainTitle)) {
            lines.removeFirst()
        }
        let fragments = note.attachments.compactMap(\.recognizedText)
            + (note.board?.cards.flatMap { [$0.title, $0.details] } ?? [])
        let description = compactWhitespace((lines + fragments).joined(separator: " "))
        attributes.contentDescription = String((description.isEmpty ? fallbackDescription : description).prefix(300))
        // Keep the complete content searchable, including matches beyond the snippet.
        attributes.textContent = ([MarkdownPlainText.searchableDocument(note.body)] + fragments).joined(separator: "\n")
        attributes.keywords = note.tags
        attributes.contentCreationDate = note.creationDate
        attributes.contentModificationDate = note.modified
        if let folder, folder.id == note.folderID, !folder.isDeleted {
            attributes.containerIdentifier = folder.id.uuidString
            attributes.containerTitle = folder.name
            attributes.containerDisplayName = folder.name
        }

        let item = CSSearchableItem(uniqueIdentifier: note.id.uuidString, domainIdentifier: "notes", attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    private static func plainText(_ markdown: String) -> String {
        MarkdownPlainText.inline(markdown)
    }

    private static func compactWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
