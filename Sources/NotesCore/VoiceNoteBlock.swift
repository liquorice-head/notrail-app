import Foundation

/// Semantic note content from voice instructions, rendered into the editor's native Markdown.
public struct VoiceNoteBlock: Codable, Equatable, Sendable {
    public static let formattingInstructions = """
    Honor direct spoken requests for the note's structure: checklists, bullet/numbered lists, headings, paragraphs, quotes, code, tables and inline bold/italic. Create actual Markdown structure, not a sentence describing it. A checklist uses a separate '- [ ] item' line for each unchecked item and '- [x] item' for an explicitly completed item; never substitute bullets, numbering, Unicode squares or a comma-separated sentence. Bullet lists use '- item'; ordered lists use '1. item', '2. item', etc. Headings use '#', '##', '###'; code uses fenced blocks; quotes use '> text'; tables use a header and separator row. Note title is separate from body headings. Preserve item wording and order, exact numbers and dates. Apply spoken paragraph breaks and inline emphasis when explicitly requested. Remove the formatting directions from the rendered content. Honor explicit self-corrections. For 'write verbatim/as text/don't format' or quoted examples discussing these commands, preserve the words instead of executing them. Do not infer an actionable checklist merely from the word 'checklist' in ordinary prose, and do not invent tasks or fill an unspecified table with invented facts.
    """

    public enum Kind: String, Codable, Sendable {
        case paragraph, heading, bullet, numbered, checklist, quote, code

        var isList: Bool { self == .bullet || self == .numbered || self == .checklist }
    }

    public var kind: Kind
    public var text: String
    public var checked: Bool?
    public var level: Int?

    public init(_ kind: Kind, _ text: String, checked: Bool? = nil, level: Int? = nil) {
        self.kind = kind
        self.text = text
        self.checked = checked
        self.level = level
    }

    public static func markdown(_ blocks: [Self]) throws -> String {
        var result = ""
        var previous: Kind?
        var number = 0
        for block in blocks {
            let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw VoiceCommand.Failure.missingContent }
            let rendered: String
            switch block.kind {
            case .paragraph: rendered = text
            case .heading:
                let level = block.level ?? 2
                guard (1...6).contains(level) else { throw VoiceCommand.Failure.invalidContent }
                rendered = String(repeating: "#", count: level) + " " + text.components(separatedBy: .newlines).joined(separator: " ")
            case .bullet: rendered = "- " + text.replacingOccurrences(of: "\n", with: "\n  ")
            case .numbered:
                number = previous == .numbered ? number + 1 : 1
                rendered = "\(number). " + text.replacingOccurrences(of: "\n", with: "\n   ")
            case .checklist:
                rendered = (block.checked == true ? "- [x] " : "- [ ] ") + text.replacingOccurrences(of: "\n", with: "\n  ")
            case .quote: rendered = text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
            case .code:
                let longestRun = text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
                let fence = String(repeating: "`", count: max(3, longestRun + 1))
                rendered = fence + "\n" + block.text + "\n" + fence
            }
            if !result.isEmpty { result += previous == block.kind && block.kind.isList ? "\n" : "\n\n" }
            result += rendered
            previous = block.kind
        }
        return result
    }
}
