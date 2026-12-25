import Foundation

/// A note-local file/image reference. It cannot resolve an arbitrary filesystem path.
public enum NoteAttachmentReference {
    struct Match {
        let id: UUID
        let range: Range<String.Index>
        let label: Range<String.Index>
    }

    public static func id(in text: String) -> UUID? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("![") || value.hasPrefix("["), value.hasSuffix(")") else { return nil }
        return matches(in: value).first { $0.range == value.startIndex..<value.endIndex }?.id
    }

    public static func ids(in markdown: String) -> Set<UUID> {
        Set(MarkdownBlock.parse(markdown).compactMap { block in
            guard block.kind != .code, block.kind != .table else { return nil }
            return id(in: block.text)
        })
    }

    /// Find explicit attachment links without treating literal code as an anchor.
    static func matches(in source: String) -> [Match] {
        guard source.range(of: "attachment:", options: .caseInsensitive) != nil else { return [] }
        let destination = #/
            \([ \t]*
            (?: <(?i:attachment:)(?<bracketed>[0-9a-fA-F-]{36})> | (?i:attachment:)(?<plain>[0-9a-fA-F-]{36}) )
            (?: [ \t]+ (?: "(?:\\.|[^"\\\n])*" | '(?:\\.|[^'\\\n])*' | \((?:\\.|[^()\\\n])*\) ) )?
            [ \t]*\)
            /#
        var matches: [Match] = []
        scanLinks(in: source) { start, label, next in
            guard let match = source[next...].prefixMatch(of: destination),
                  let uuid = match.bracketed ?? match.plain, let id = UUID(uuidString: String(uuid)) else { return nil }
            matches.append(Match(id: id, range: start..<match.range.upperBound, label: label))
            return match.range.upperBound
        }
        return matches.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Relative file destinations in Markdown text only. The importer checks
    /// the resolved path against its selected directory before reading bytes.
    public static func relativeFilePaths(in markdown: String) -> [String] {
        // Prefer the standard destination and optional title. Accept legacy
        // unbracketed filenames with spaces only when that grammar fails.
        let destination = #/
            \(\h*
            (?: <(?<bracketed>[^<>\r\n]+)>
              | (?<plain>(?:[^()<>\s]|\([^()\r\n]*\))+)
              | (?<legacy>[^()<>"\r\n]+?)
            )
            (?: \h+ (?: "(?:\\.|[^"\\\n])*" | '(?:\\.|[^'\\\n])*' | \((?:\\.|[^()\\\n])*\) ) )?
            \h*\)
            /#
        var paths: [String] = []
        for block in MarkdownBlock.parse(markdown) where block.kind != .code {
            let source = block.text
            guard source.contains("](") else { continue }
            scanLinks(in: source) { _, _, next in
                guard let match = source[next...].prefixMatch(of: destination),
                      let target = match.bracketed ?? match.plain ?? match.legacy else { return nil }
                let path = String(target)
                let decoded = path.removingPercentEncoding ?? path
                if !decoded.hasPrefix("/"), !decoded.contains("\0"), URL(string: decoded)?.scheme == nil {
                    paths.append(decoded)
                }
                return match.range.upperBound
            }
        }
        return paths
    }

    private static func scanLinks(in source: String,
                                  visit: (String.Index, Range<String.Index>, String.Index) -> String.Index?) {
        var brackets: [(opening: String.Index, labelStart: String.Index)] = []
        var index = source.startIndex
        while index < source.endIndex {
            let next = source.index(after: index)
            switch source[index] {
            case "\\" where next < source.endIndex:
                index = source.index(after: next)
            case "`":
                let opening = source[index...].prefix(while: { $0 == "`" })
                index = endOfCodeSpan(in: source, after: opening.endIndex, width: opening.count) ?? opening.endIndex
            case "!" where next < source.endIndex && source[next] == "[":
                let labelStart = source.index(after: next)
                brackets.append((opening: index, labelStart: labelStart))
                index = labelStart
            case "[":
                brackets.append((opening: index, labelStart: next))
                index = next
            case "]":
                let opening = brackets.popLast()
                if let opening, let end = visit(opening.opening, opening.labelStart..<index, next) {
                    index = end
                } else {
                    index = next
                }
            default:
                index = next
            }
        }
    }

    private static func endOfCodeSpan(in source: String, after opening: String.Index, width: Int) -> String.Index? {
        var tail = source[opening...]
        while let tick = tail.firstIndex(of: "`") {
            let run = tail[tick...].prefix(while: { $0 == "`" })
            if run.count == width { return run.endIndex }
            tail = tail[run.endIndex...]
        }
        return nil
    }

    static func removing(_ id: UUID, from markdown: String) -> String {
        rewrite(markdown, includingTables: false) { block, source, matches in
            let owned = matches.filter { $0.id == id }
            guard !owned.isEmpty else { return nil }
            if Self.id(in: block.text) == id { return "" }
            return replacingMatches(in: source, matches: owned) { _ in "" }
                + block.raw.dropFirst(source.count)
        }
    }

    static func restoring(in markdown: String, available: Set<UUID>) -> (body: String, attached: Set<UUID>) {
        var attached: Set<UUID> = []
        let body = rewrite(markdown, includingTables: true) { block, source, matches in
            attached.formUnion(matches.map(\.id).filter { available.contains($0) })
            let unresolved = matches.filter { !available.contains($0.id) }
            guard !unresolved.isEmpty else { return nil }
            return replacingMatches(in: source, matches: unresolved) { match in
                WebClipNote.markdownLiteral(MarkdownPlainText.inline(String(source[match.label])))
            } + block.raw.dropFirst(source.count)
        }
        return (body, attached)
    }

    private static func rewrite(_ markdown: String, includingTables: Bool,
                                edit: (MarkdownBlock, String, [Match]) -> String?) -> String {
        var revised = markdown
        for block in MarkdownBlock.parse(markdown).reversed()
            where block.kind != .code && (includingTables || block.kind != .table) {
            let source = block.rawWithoutLayout
            let references = matches(in: source)
            guard !references.isEmpty, let replacement = edit(block, source, references) else { continue }
            revised = block.replacing(in: revised, with: replacement)
        }
        return revised
    }

    private static func replacingMatches(in source: String, matches: [Match], with replacement: (Match) -> String) -> String {
        var updated = ""
        var start = source.startIndex
        for match in matches where match.range.lowerBound >= start {
            updated += source[start..<match.range.lowerBound]
            updated += replacement(match)
            start = match.range.upperBound
        }
        return updated + source[start...]
    }
}
