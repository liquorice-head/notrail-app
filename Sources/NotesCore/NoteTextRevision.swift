import Foundation

/// Model output is a proposal for the prose in a note. Keep the original source of
/// front matter, structural blocks and file anchors outside of the model's input.
public struct NoteTextRevision: Sendable {
    private let source: String
    private let lines: [String]
    private let ranges: [Range<Int>]

    public init(_ source: String) {
        self.source = source
        lines = source.components(separatedBy: "\n")
        var ranges: [Range<Int>] = []
        var first: Int?
        var end = 0
        func finish() {
            guard let start = first else { return }
            ranges.append(start..<end)
            first = nil
        }
        for block in MarkdownBlock.parse(source) {
            if block.kind == .code || block.kind == .table || block.kind == .divider ||
                block.raw.localizedCaseInsensitiveContains("attachment:") ||
                block.checklistReminder != nil || block.layout != MarkdownParagraphLayout() {
                finish()
            } else {
                first = first ?? block.lines.lowerBound
                end = block.lines.upperBound
            }
        }
        finish()
        self.ranges = ranges
    }

    public var passages: [String] { ranges.map { lines[$0].joined(separator: "\n") } }

    public func applying(_ replacements: [String], proofreading: Bool) -> String? {
        guard replacements.count == ranges.count, !ranges.isEmpty else { return nil }
        var output: [String] = []
        var cursor = 0
        for (range, replacement) in zip(ranges, replacements) {
            let old = lines[range].joined(separator: "\n")
            let new = replacement.trimmingCharacters(in: .newlines)
            guard !new.allSatisfy(\.isWhitespace),
                  Self.protectedTokens(old) == Self.protectedTokens(new),
                  !new.localizedCaseInsensitiveContains("attachment:") else { return nil }
            let before = MarkdownBlock.parse(old)
            let after = MarkdownBlock.parse(new)
            guard !after.isEmpty, !after.contains(where: { $0.kind == .code }),
                  MarkdownFrontMatter.parse(new) == nil else { return nil }
            if proofreading {
                guard before.map(\.kind) == after.map(\.kind),
                      Self.emphasis(old) == Self.emphasis(new) else { return nil }
            } else {
                let checklist: (MarkdownBlock) -> Bool? = { block in
                    if case .checklist(let done) = block.kind { return done }
                    return nil
                }
                let states = before.compactMap(checklist)
                guard states.isEmpty || states == after.compactMap(checklist),
                      Self.emphasis(new).starts(with: Self.emphasis(old)) else { return nil }
            }
            output.append(contentsOf: lines[cursor..<range.lowerBound])
            output.append(new)
            cursor = range.upperBound
        }
        output.append(contentsOf: lines[cursor...])
        let result = output.joined(separator: "\n")
        guard MarkdownFrontMatter.parse(result)?.prefix == MarkdownFrontMatter.parse(source)?.prefix,
              NoteAttachmentReference.ids(in: source) == NoteAttachmentReference.ids(in: result) else { return nil }
        return result
    }

    private static func protectedTokens(_ value: String) -> [String] {
        value.matches(of: #/`[^`\n]*`|<[^<>\n]+>|!?\[[^\]\n]*\]\([^\n]*?\)|\[\[[^\]\n]+\]\]|https?://[^\s<>]+/#)
            .map { String($0.output) }
    }

    private static func emphasis(_ value: String) -> [String] {
        value.matches(of: #/\*+|_+|~~/#).map { String($0.output) }
    }
}
