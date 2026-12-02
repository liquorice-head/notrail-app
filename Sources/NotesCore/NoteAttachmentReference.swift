import Foundation

/// A note-local file/image reference. It cannot resolve an arbitrary filesystem path.
public enum NoteAttachmentReference {
    public static func id(in text: String) -> UUID? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("![") || value.hasPrefix("["), value.hasSuffix(")"),
              let separator = value.range(of: "](", options: .backwards) else { return nil }
        var address = String(value[separator.upperBound..<value.index(before: value.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        if address.hasPrefix("<"), address.hasSuffix(">") {
            address = String(address.dropFirst().dropLast())
        }
        guard address.lowercased().hasPrefix("attachment:") else { return nil }
        return UUID(uuidString: String(address.dropFirst("attachment:".count)))
    }

    public static func ids(in markdown: String) -> Set<UUID> {
        Set(MarkdownBlock.parse(markdown).compactMap { block in
            guard block.kind != .code, block.kind != .table else { return nil }
            return id(in: block.text)
        })
    }
}
