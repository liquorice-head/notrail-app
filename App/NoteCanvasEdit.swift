import NotesCore
import SwiftUI

@MainActor
struct NoteCanvasEdit {
    static let newBlock = Int.max

    let original: MarkdownBlock?
    let base: String
    let blocks: [MarkdownBlock]
    let initialText: AttributedString
    let initialLanguage: String
    var savedBody: String
    var kind: MarkdownBlock.Kind
    var layout: MarkdownParagraphLayout
    var text: AttributedString
    var language: String
    // Empty paragraphs have no parsed block identity in the native editor.
    var emptyCaretLocation: Int?

    var row: Int { original?.id ?? Self.newBlock }

    var textMatchesInitial: Bool {
        text == initialText
            && String(text.characters).utf8.elementsEqual(String(initialText.characters).utf8)
    }

    init(block: MarkdownBlock?, body: String, blocks: [MarkdownBlock]) {
        original = block
        base = body
        self.blocks = blocks
        savedBody = body
        kind = block?.kind ?? .paragraph
        layout = block?.layout ?? .init()
        let content = block?.text ?? ""
        let info = kind == .code
            ? block?.raw.components(separatedBy: "\n").first?.drop(while: { $0.isWhitespace || $0 == "`" || $0 == "~" })
            : nil
        initialLanguage = info.map { String($0).trimmingCharacters(in: .newlines) } ?? ""
        language = initialLanguage
        initialText = kind == .code ? AttributedString(content) : NoteInlineText.render(content, forEditing: true)
        text = initialText
    }

    var body: String {
        if let original, kind == original.kind, textMatchesInitial, language == initialLanguage,
           layout == original.layout { return base }
        let value = markdown
        if let original { return original.replacing(in: base, with: value) }
        if value.isEmpty { return base }
        if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        return base + (base.hasSuffix("\n\n") ? "" : base.hasSuffix("\n") ? "\n" : "\n\n") + value
    }

    var listMarker: String? {
        switch kind {
        case .checklist: "○"
        case .bullet: "•"
        case .ordered: "\(firstListNumber)."
        default: nil
        }
    }

    var firstListNumber: Int {
        guard let original, original.kind == .ordered else { return 1 }
        let digits = original.raw.drop(while: \.isWhitespace).prefix(while: \.isNumber)
        return Int(digits) ?? 1
    }

    func listNumber(at offset: Int) -> Int {
        firstListNumber + min(offset, Int.max - firstListNumber)
    }

    private var checklistReminder: ChecklistReminder? {
        guard case .checklist = kind else { return nil }
        return original?.checklistReminder
    }

    func formattedListLine(_ line: String, preservingReminder: Bool) -> String {
        guard preservingReminder, let reminder = checklistReminder else {
            return layout.applying(to: line)
        }
        return layout.applying(to: reminder.applying(to: line))
    }

    var markdown: String {
        if kind == .code {
            let content = String(text.characters)
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
            let marker: Character = original?.kind == .code && original?.raw.drop(while: \.isWhitespace).first == "~" ? "~" : "`"
            let longest = content.components(separatedBy: "\n")
                .map { $0.drop(while: \.isWhitespace).prefix(while: { $0 == marker }).count }.max() ?? 0
            let fence = String(repeating: marker, count: max(3, longest + 1))
            let info = language.trimmingCharacters(in: .whitespacesAndNewlines)
                .filter { !$0.isNewline && $0 != marker }
            return "\(fence)\(info)\n\(content)\n\(fence)"
        }

        if let original, kind == original.kind, textMatchesInitial {
            return layout.applying(to: original.rawWithoutLayout)
        }

        let value = textMatchesInitial && original?.kind != .code
            ? original?.text ?? ""
            : NoteInlineText.markdown(text)
        let content = value.trimmingCharacters(in: .newlines)
        guard checklistReminder != nil || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        let indentation = original.map { String($0.raw.prefix { $0 == " " || $0 == "\t" }) } ?? ""
        switch kind {
        case .paragraph:
            return layout.applyingToParagraphs(in: content)
        case .heading(let level):
            let lines = content.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let heading = layout.applying(to: indentation + String(repeating: "#", count: level) + " " + lines[0])
            return lines.count == 1 ? heading : heading + "\n" + layout.applyingToParagraphs(in: String(lines[1]))
        case .quote:
            return content.components(separatedBy: "\n").map { line in
                line.trimmingCharacters(in: .whitespaces).isEmpty ? line : layout.applying(to: indentation + "> " + line)
            }.joined(separator: "\n")
        case .bullet, .ordered, .checklist:
            return content.components(separatedBy: "\n").enumerated().map { offset, line in
                guard (offset == 0 && checklistReminder != nil) || !line.trimmingCharacters(in: .whitespaces).isEmpty
                else { return line }
                let prefix: String
                switch kind {
                case .checklist(let done): prefix = done && offset == 0 ? "- [x] " : "- [ ] "
                case .ordered: prefix = "\(listNumber(at: offset)). "
                default: prefix = "- "
                }
                return formattedListLine(indentation + prefix + line, preservingReminder: offset == 0)
            }.joined(separator: "\n")
        case .code, .table, .divider:
            return content
        }
    }
}
