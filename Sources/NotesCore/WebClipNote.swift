import Foundation

/// Creates an ordinary editable note from a browser text selection.
/// The source stays in the body so it survives Markdown export and sync.
public enum WebClipNote {
    public static func make(pageTitle: String, selectedText: String, sourceURL: URL, comment: String,
                            sourceLabel: String = "Source", commentLabel: String = "Comment") -> Note {
        let page = singleLine(pageTitle)
        let title = page.isEmpty ? (sourceURL.host ?? sourceURL.absoluteString) : page
        let selection = normalized(selectedText).trimmingCharacters(in: .whitespacesAndNewlines)
        let comment = normalized(comment).trimmingCharacters(in: .whitespacesAndNewlines)

        var sections: [String] = []
        if !selection.isEmpty {
            sections.append(selection.components(separatedBy: "\n")
                .map { $0.isEmpty ? ">" : "> " + markdownLiteral($0) }
                .joined(separator: "\n"))
        }

        // Angle-bracket destinations keep punctuation in query strings inside the link.
        let destination = sourceURL.absoluteString
            .replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
        sections.append("\(sourceLabel): [\(markdownLiteral(title))](<\(destination)>)")
        if !comment.isEmpty {
            sections.append("\(commentLabel):\n\(comment.components(separatedBy: "\n").map(markdownLiteral).joined(separator: "\n"))")
        }
        return Note(title: title, body: sections.joined(separator: "\n\n"))
    }

    private static func singleLine(_ value: String) -> String {
        normalized(value).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    private static func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// Shared text is data, not Markdown supplied by the author of the note.
    static func markdownLiteral(_ value: String) -> String {
        let scalars = Array(value.unicodeScalars)
        let markers = CharacterSet(charactersIn: "\\`*_{}[]#!|<>")
        let first = scalars.firstIndex { !CharacterSet.whitespaces.contains($0) }
        var numberedSeparator: Int?
        if let first, CharacterSet.decimalDigits.contains(scalars[first]) {
            var end = first
            while end < scalars.count, CharacterSet.decimalDigits.contains(scalars[end]) { end += 1 }
            if end + 1 < scalars.count, (scalars[end] == "." || scalars[end] == ")"),
               CharacterSet.whitespaces.contains(scalars[end + 1]) {
                numberedSeparator = end
            }
        }
        var result = ""
        for (index, scalar) in scalars.enumerated() {
            let listMarker = index == first && (scalar == "-" || scalar == "+" || scalar == "=")
            if markers.contains(scalar) || listMarker || index == numberedSeparator { result.append("\\") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}
