import Foundation

/// Rich inline markup is retained in the document, but never shown in summaries.
public enum MarkdownPlainText {
    private static let breaksPattern = try! NSRegularExpression(pattern: #"(?is)<\s*br\b[^>]*>"#)
    private static let tagsPattern = try! NSRegularExpression(pattern: #"(?is)</?\s*(?:span|font|strong|em|u|s|del|strike|b|i|mark|a|code|sup|sub)\b[^>]*>"#)
    private static let anchorsPattern = try! NSRegularExpression(pattern: #"(?is)<a\s+href\s*=\s*(["'])(.*?)\1\s*>"#)

    public static func inline(_ source: String) -> String {
        let text = removingRichMarkup(source)
        if !text.contains(where: { "\\&`*_[]<>~".contains($0) }) { return text }
        guard let rendered = try? AttributedString(markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return text }
        return String(rendered.characters)
    }

    private static func removingRichMarkup(_ source: String) -> String {
        let (protected, literals) = source.contains("<") ? protectingLiteralMarkup(source) : (source, [])
        let breaks = protected.contains("<") ? breaksPattern.stringByReplacingMatches(in: protected,
            range: NSRange(protected.startIndex..., in: protected), withTemplate: "\n") : protected
        let text = breaks.contains("<") ? tagsPattern.stringByReplacingMatches(in: breaks,
            range: NSRange(breaks.startIndex..., in: breaks), withTemplate: "") : breaks
        return literals.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Strip editor markup without stripping tags that CommonMark treats as
    /// literal text. Backtick runs close only with an equally long run; escapes
    /// outside a code span consume the next character.
    private static func protectingLiteralMarkup(_ source: String) -> (String, [(String, String)]) {
        guard source.contains("`") || source.contains("\\<") else { return (source, []) }
        let units = Array(source.utf16)
        var ranges: [NSRange] = []
        var cursor = 0
        while cursor < units.count {
            if units[cursor] == 92, cursor + 1 < units.count {
                if units[cursor + 1] == 60 { ranges.append(NSRange(location: cursor, length: 2)) }
                cursor += 2
                continue
            }
            guard units[cursor] == 96 else { cursor += 1; continue }
            let start = cursor
            while cursor < units.count, units[cursor] == 96 { cursor += 1 }
            let width = cursor - start
            var search = cursor
            while search < units.count {
                guard units[search] == 96 else { search += 1; continue }
                let close = search
                while search < units.count, units[search] == 96 { search += 1 }
                if search - close == width {
                    ranges.append(NSRange(location: start, length: search - start))
                    cursor = search
                    break
                }
            }
        }
        guard !ranges.isEmpty else { return (source, []) }
        let original = source as NSString
        let protected = NSMutableString(string: source)
        let salt = UUID().uuidString
        let literals = ranges.enumerated().map { index, range in
            ("\u{E000}\(salt)\(index)\u{E001}", original.substring(with: range))
        }
        for index in ranges.indices.reversed() {
            protected.replaceCharacters(in: ranges[index], with: literals[index].0)
        }
        return (protected as String, literals)
    }

    public static func document(_ source: String) -> String {
        visibleDocument(MarkdownBlock.parse(source))
    }

    private static func visibleDocument(_ blocks: [MarkdownBlock]) -> String {
        blocks.map { block in
            switch block.kind {
            case .code: block.text
            case .divider: ""
            case .table: block.tableRows.map { $0.map(inline).joined(separator: " ") }.joined(separator: "\n")
            default: inline(block.text)
            }
        }.joined(separator: "\n")
    }

    /// Search retains semantic link targets while summaries show visible text.
    public static func searchableDocument(_ source: String) -> String {
        let blocks = MarkdownBlock.parse(source)
        var destinations: Set<String> = []
        func collect(_ text: String) {
            guard let rendered = try? AttributedString(markdown: text,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return }
            for run in rendered.runs {
                guard let url = run.link,
                      !["javascript", "data", "vbscript"].contains(url.scheme?.lowercased() ?? "") else { continue }
                destinations.insert(url.absoluteString)
            }
        }
        for block in blocks where block.kind != .code {
            let fragments = block.kind == .table ? block.tableRows.flatMap { $0 } : [block.text]
            for fragment in fragments {
                if fragment.contains("[") { collect(removingRichMarkup(fragment)) }
                guard fragment.range(of: "<a", options: .caseInsensitive) != nil else { continue }
                let protected = protectingLiteralMarkup(fragment).0
                for match in anchorsPattern.matches(in: protected, range: NSRange(protected.startIndex..., in: protected)) {
                    guard let range = Range(match.range(at: 2), in: protected) else { continue }
                    // Foundation decodes URL entities as link destinations,
                    // unlike parsing a bare URL label containing '&amp;'.
                    collect("[link](<\(protected[range])>)")
                }
            }
        }
        return ([visibleDocument(blocks)] + destinations.sorted()).joined(separator: "\n")
    }
}
