import Foundation

/// A heading owns the following blocks until a heading of the same or a higher
/// level. Line ranges refer to the original Markdown, including blank lines.
public struct NoteHeadingSection: Equatable, Sendable {
    public let heading: MarkdownBlock
    public let level: Int
    /// Identity is independent of source line numbers and inline formatting.
    public let key: String
    public let contentLines: Range<Int>
}

public enum NoteHeadingFolding {
    public static func sections(in source: String, excludingBodyTitle: Bool = true) -> [NoteHeadingSection] {
        let blocks = MarkdownBlock.parse(source)
        let lineCount = source.components(separatedBy: "\n").count
        var boundaries = [Int](repeating: blocks.count, count: blocks.count)
        var open: [(index: Int, level: Int)] = []
        var contentCounts = [0]

        // Resolve nesting once, including headings that have no fold control.
        // Those headings still terminate the preceding section.
        for (index, block) in blocks.enumerated() {
            if case .heading(let level) = block.kind {
                while let parent = open.last, parent.level >= level {
                    boundaries[parent.index] = index
                    open.removeLast()
                }
                open.append((index, level))
            }
            contentCounts.append(contentCounts.last! + (hasVisibleContent(block) ? 1 : 0))
        }

        var occurrences: [String: Int] = [:]
        return blocks.enumerated().compactMap { index, block in
            guard case .heading(let level) = block.kind else { return nil }
            // The imported first H1 is the note title, rather than a section.
            guard !(excludingBodyTitle && index == 0 && level == 1) else { return nil }
            let label = normalizedLabel(block.text)
            guard !label.isEmpty else { return nil }
            let identity = "\(level):\(label.utf8.count):\(label)"
            let occurrence = occurrences[identity, default: 0]
            occurrences[identity] = occurrence + 1

            let boundary = boundaries[index]
            guard contentCounts[boundary] > contentCounts[index + 1] else { return nil }
            let endLine = boundary < blocks.count ? blocks[boundary].lines.lowerBound : lineCount
            return NoteHeadingSection(heading: block, level: level,
                key: "heading-v1:\(identity):\(occurrence)",
                contentLines: block.lines.upperBound..<endLine)
        }
    }

    private static func normalizedLabel(_ source: String) -> String {
        MarkdownPlainText.inline(source).precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func hasVisibleContent(_ block: MarkdownBlock) -> Bool {
        if block.kind == .paragraph, NoteAttachmentReference.id(in: block.text) != nil { return true }
        return switch block.kind {
        case .divider, .table, .bullet, .ordered, .checklist, .quote: true
        case .code: !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: !normalizedLabel(block.text).isEmpty
        }
    }
}
