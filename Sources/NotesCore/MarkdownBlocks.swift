import Foundation

public struct MarkdownParagraphLayout: Equatable, Sendable {
    public enum Alignment: String, CaseIterable, Sendable { case left, center, right }
    public enum LineSpacing: String, CaseIterable, Sendable {
        case single = "1", oneAndAHalf = "1.5", double = "2"
    }

    public static let maximumIndent = 4
    public var alignment: Alignment
    public var spacing: LineSpacing
    public private(set) var indent: Int

    public init(alignment: Alignment = .left, spacing: LineSpacing = .single, indent: Int = 0) {
        self.alignment = alignment
        self.spacing = spacing
        self.indent = max(0, min(indent, Self.maximumIndent))
    }

    public mutating func changeIndent(by delta: Int) {
        indent = max(0, min(indent + delta, Self.maximumIndent))
    }

    // Keep ordinary Markdown readable in other apps: the optional layout is an HTML comment.
    public func applying(to markdown: String) -> String {
        applyingToParagraphs(in: markdown)
    }

    public func applyingToParagraphs(in markdown: String) -> String {
        guard self != Self() || markdown.contains("<!-- notes:paragraph ") else { return markdown }
        let marker = self == Self() ? "" : " <!-- notes:paragraph align=\(alignment.rawValue) spacing=\(spacing.rawValue) indent=\(indent) -->"
        var lines = markdown.components(separatedBy: "\n")
        for block in MarkdownBlock.parse(markdown) where block.kind.supportsParagraphLayout {
            let index = block.lines.upperBound - 1
            let cr = lines[index].hasSuffix("\r") ? "\r" : ""
            let prose = Self.split(String(lines[index].dropLast(cr.count))).text
            lines[index] = prose + marker + cr
        }
        return lines.joined(separator: "\n")
    }

    static func split(_ line: String) -> (text: String, layout: Self?) {
        guard line.hasSuffix(" -->"),
              let match = line.firstMatch(of: /[ ]<!-- notes:paragraph align=(left|center|right) spacing=(1|1\.5|2) indent=([0-4]) -->$/),
              let alignment = Alignment(rawValue: String(match.1)),
              let spacing = LineSpacing(rawValue: String(match.2)),
              let indent = Int(match.3)
        else { return (line, nil) }
        return (String(line[..<match.range.lowerBound]), Self(alignment: alignment, spacing: spacing, indent: indent))
    }
}

public struct MarkdownBlock: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(Int), paragraph, quote, code, bullet, ordered, checklist(Bool), table, divider

        public var supportsParagraphLayout: Bool {
            switch self {
            case .code, .table, .divider: false
            default: true
            }
        }
    }

    public let lines: Range<Int>
    public let raw: String
    public let text: String
    public let kind: Kind
    public let layout: MarkdownParagraphLayout
    public let checklistReminder: ChecklistReminder?
    public var id: Int { lines.lowerBound }

    /// An editable blank line omitted by the block parser's reading view.
    public static func emptyParagraph(at line: Int) -> Self {
        precondition(line >= 0 && line < Int.max)
        return Self(lines: line..<(line + 1), raw: "", text: "", kind: .paragraph, layout: .init(),
                    checklistReminder: nil)
    }

    public var rawWithoutLayout: String {
        guard kind.supportsParagraphLayout else { return raw }
        let prose = raw.dropLast(raw.hasSuffix("\r") ? 1 : 0)
        let start = prose.lastIndex(where: \.isNewline).map { prose.index(after: $0) } ?? prose.startIndex
        return prose[..<start] + MarkdownParagraphLayout.split(String(prose[start...])).text
    }

    public var rawWithoutLayoutOrChecklistReminder: String {
        let line = rawWithoutLayout
        return checklistReminder == nil ? line : ChecklistReminder.split(line).text
    }

    /// Compact library summaries read a single source line instead of parsing the whole note.
    static func removingEditorMetadata(fromSummaryLine line: String) -> String {
        let prose = MarkdownParagraphLayout.split(line).text
        guard ChecklistReminder.mayExist(in: prose), case .checklist? = structure(prose)?.0 else { return prose }
        return ChecklistReminder.split(prose).text
    }

    public static func parse(_ source: String) -> [Self] {
        // Keep source bytes for stable row identity and edits. Only the parser
        // sees logical lines, without the CR half of a Windows line ending.
        let original = source.components(separatedBy: "\n")
        var lines = original
        if source.utf8.contains(13) {
            for row in lines.indices.dropLast() where lines[row].last == "\r" {
                lines[row].removeLast()
            }
        }
        var blocks: [Self] = []
        var index = MarkdownFrontMatter.parse(source)?.lineCount ?? 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { index += 1; continue }
            let start = index
            let kind: Kind
            var text: String
            let formatted = MarkdownParagraphLayout.split(line)
            var layout: MarkdownParagraphLayout?
            var checklistReminder: ChecklistReminder?
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                kind = .code
                let fence = String(trimmed.prefix(while: { $0 == trimmed.first }))
                index += 1
                let first = index
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence), candidate.allSatisfy({ $0 == fence.first }) { break }
                    index += 1
                }
                text = lines[first..<index].joined(separator: "\n")
                if index < lines.count { index += 1 }
            } else if index + 1 < lines.count, line.contains("|"), isTableSeparator(lines[index + 1]) {
                kind = .table
                index += 2
                while index < lines.count && lines[index].contains("|") && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
                text = lines[start..<index].joined(separator: "\n")
            } else if let structure = structure(formatted.text) {
                kind = structure.0
                text = structure.1
                if case .checklist = kind {
                    let reminder = ChecklistReminder.split(formatted.text)
                    if let value = reminder.reminder, let prose = Self.structure(reminder.text) {
                        text = prose.1
                        checklistReminder = value
                    }
                }
                layout = kind.supportsParagraphLayout ? formatted.layout : nil
                index += 1
            } else {
                kind = .paragraph
                layout = formatted.layout
                var content = [formatted.text]
                index += 1
                while layout == nil, index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty,
                      !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```"),
                      !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("~~~"),
                      !(index + 1 < lines.count && lines[index].contains("|") && isTableSeparator(lines[index + 1])) {
                    let next = MarkdownParagraphLayout.split(lines[index])
                    guard structure(next.text) == nil else { break }
                    content.append(next.text)
                    layout = next.layout
                    index += 1
                }
                text = content.joined(separator: "\n")
                // File anchors occupy their own native row even next to a caption.
                // Scan the paragraph first so a multiline code span stays literal.
                if content.count > 1, text.range(of: "attachment:", options: .caseInsensitive) != nil {
                    let starts = Set(NoteAttachmentReference.matches(in: text).map { $0.range.lowerBound })
                    var cursor = text.startIndex
                    var first = 0
                    func appendParagraph(_ span: Range<Int>) {
                        guard !span.isEmpty else { return }
                        let rows = (start + span.lowerBound)..<(start + span.upperBound)
                        blocks.append(Self(lines: rows, raw: original[rows].joined(separator: "\n"),
                                           text: content[span].joined(separator: "\n"), kind: .paragraph,
                                           layout: span.upperBound == content.count ? layout ?? .init() : .init(),
                                           checklistReminder: nil))
                    }
                    for row in content.indices {
                        let line = content[row]
                        if NoteAttachmentReference.id(in: line) != nil,
                           starts.contains(text.index(cursor, offsetBy: line.prefix(while: \.isWhitespace).count)) {
                            appendParagraph(first..<row)
                            appendParagraph(row..<(row + 1))
                            first = row + 1
                        }
                        if row + 1 < content.count { cursor = text.utf8.index(cursor, offsetBy: line.utf8.count + 1) }
                    }
                    if first > 0 {
                        appendParagraph(first..<content.count)
                        continue
                    }
                }
            }
            blocks.append(Self(lines: start..<index, raw: original[start..<index].joined(separator: "\n"),
                               text: text, kind: kind, layout: layout ?? .init(), checklistReminder: checklistReminder))
        }
        return blocks
    }

    public func replacing(in source: String, with value: String) -> String {
        var original = source.components(separatedBy: "\n")
        guard lines.upperBound <= original.count, original[lines].joined(separator: "\n") == raw else { return source }
        var replacement = value.components(separatedBy: "\n")
        if raw.hasSuffix("\r") || raw.contains("\r\n") {
            for row in replacement.indices where (row + 1 < replacement.count || raw.hasSuffix("\r"))
                && !replacement[row].hasSuffix("\r") {
                replacement[row].append("\r")
            }
        }
        original.replaceSubrange(lines, with: replacement)
        return original.joined(separator: "\n")
    }

    /// Returns nil when the original row has changed since the editor opened it.
    public func settingChecklistReminder(_ value: ChecklistReminder?, in source: String) -> String? {
        guard case .checklist = kind else { return nil }
        var original = source.components(separatedBy: "\n")
        guard lines.upperBound <= original.count, original[id].utf8.elementsEqual(raw.utf8),
              Self.parse(source).contains(where: { $0.id == id && $0.kind == kind }) else { return nil }
        guard checklistReminder != value else { return source }
        let cr = raw.hasSuffix("\r") ? "\r" : ""
        let formatted = MarkdownParagraphLayout.split(String(raw.dropLast(cr.count)))
        let prose = ChecklistReminder.split(formatted.text).text
        let update = value?.applying(to: prose) ?? prose
        original[id] = (formatted.layout?.applying(to: update) ?? update) + cr
        return original.joined(separator: "\n")
    }

    public struct ChecklistToggle: Sendable {
        public let body: String
        public let destinationRow: Int
    }

    public func togglingChecklist(in source: String, moveCompletedToEnd: Bool, preservingRow: Int? = nil) -> String {
        checklistToggle(in: source, moveCompletedToEnd: moveCompletedToEnd, preservingRow: preservingRow)?.body ?? source
    }

    public func checklistToggle(in source: String, moveCompletedToEnd: Bool, preservingRow: Int? = nil) -> ChecklistToggle? {
        guard case .checklist(let done) = kind, let opening = raw.firstIndex(of: "[") else { return nil }
        let blocks = Self.parse(source)
        guard blocks.contains(where: { $0.lines == lines && $0.raw.utf8.elementsEqual(raw.utf8) }) else { return nil }

        var original = source.components(separatedBy: "\n")
        var toggled = raw
        let mark = raw.index(after: opening)
        toggled.replaceSubrange(mark...mark, with: done ? " " : "x")
        original[id] = toggled
        var destinationRow = id

        if moveCompletedToEnd, id != preservingRow {
            let groups = Self.checklistGroups(in: blocks, at: Self.indentation(of: raw), preservingRow: preservingRow)
            if var group = groups.first(where: { $0.contains(where: { $0.row == id }) }),
               let index = group.firstIndex(where: { $0.row == id }) {
                group[index].completed = !done
                if let order = Self.checklistOrder(for: group, justCompletedRow: done ? nil : id) {
                    var reordered: [String] = []
                    for item in order.items {
                        if item.row == id { destinationRow = order.range.lowerBound + reordered.count }
                        reordered.append(contentsOf: original[item.lines])
                    }
                    Self.preserveLineEndings(of: original[order.range], in: &reordered)
                    original.replaceSubrange(order.range, with: reordered)
                }
            }
        }
        return ChecklistToggle(body: original.joined(separator: "\n"), destinationRow: destinationRow)
    }

    public struct ChecklistOrder: Sendable {
        public let body: String
        /// The new position of each input source line, including blank lines.
        public let linePositions: [Int]
    }

    /// Moves completed siblings after pending siblings within each checklist.
    /// A preserved row, such as an imported title, stays outside the sort.
    public static func sortingCompletedChecklistItems(in source: String, preservingRow: Int? = nil,
                                                      justCompletedChecklistRow: Int? = nil) -> ChecklistOrder? {
        let blocks = parse(source)
        let indentations = Set(blocks.compactMap { block -> Substring? in
            guard block.id != preservingRow, case .checklist = block.kind else { return nil }
            return indentation(of: block.raw)
        })
        guard !indentations.isEmpty else { return nil }

        let lines = source.components(separatedBy: "\n")
        var lineOrder = Array(lines.indices)
        var changed = false
        // Reorder descendants before their containing items. Each replacement
        // has the same length, keeping source group bounds valid at every level.
        for depth in indentations.sorted(by: { $0.count > $1.count }) {
            for group in checklistGroups(in: blocks, at: depth, preservingRow: preservingRow) {
                guard let order = checklistOrder(for: group, justCompletedRow: justCompletedChecklistRow) else { continue }
                let reordered = order.items.flatMap { lineOrder[$0.lines] }
                lineOrder.replaceSubrange(order.range, with: reordered)
                changed = true
            }
        }
        guard changed else { return nil }

        var linePositions = lineOrder
        for (position, original) in lineOrder.enumerated() {
            linePositions[original] = position
        }
        var reordered = lineOrder.map { lines[$0] }
        preserveLineEndings(of: lines[...], in: &reordered)
        return ChecklistOrder(body: reordered.joined(separator: "\n"), linePositions: linePositions)
    }

    // The CR half of a CRLF belongs to its position, even when the last
    // checklist item has no final line break and moves up in the list.
    private static func preserveLineEndings(of original: ArraySlice<String>, in reordered: inout [String]) {
        for (row, line) in original.enumerated() {
            if line.hasSuffix("\r") != reordered[row].hasSuffix("\r") {
                if line.hasSuffix("\r") { reordered[row].append("\r") }
                else { reordered[row].removeLast() }
            }
        }
    }

    private struct ChecklistItem {
        var lines: Range<Int>
        var completed: Bool
        var canMove = true
        var row: Int { lines.lowerBound }
    }

    private static func checklistOrder(for group: [ChecklistItem], justCompletedRow: Int?)
        -> (range: Range<Int>, items: [ChecklistItem])? {
        guard let first = group.first, let last = group.last, group.allSatisfy(\.canMove) else { return nil }
        let pending = group.filter { !$0.completed }
        let completed = group.filter { $0.completed && $0.row != justCompletedRow }
        let newest = group.filter { $0.completed && $0.row == justCompletedRow }
        let reordered = pending + completed + newest
        guard !group.elementsEqual(reordered, by: { $0.row == $1.row }) else { return nil }
        return (first.row..<last.lines.upperBound, reordered)
    }

    private static func checklistGroups(in blocks: [Self], at indentation: Substring,
                                        preservingRow: Int?) -> [[ChecklistItem]] {
        func isNested(_ line: some StringProtocol) -> Bool {
            let prefix = Self.indentation(of: line)
            return prefix.count > indentation.count && prefix.hasPrefix(indentation)
        }

        var groups: [[ChecklistItem]] = []
        var group: [ChecklistItem] = []
        var index = 0
        while index < blocks.count {
            let block = blocks[index]
            guard block.id != preservingRow, Self.indentation(of: block.raw) == indentation,
                  case .checklist(let completed) = block.kind else {
                index += 1
                continue
            }
            if group.last?.lines.upperBound != block.id {
                if group.count > 1 { groups.append(group) }
                group.removeAll(keepingCapacity: true)
            }

            var item = ChecklistItem(lines: block.lines, completed: completed)
            index += 1
            while index < blocks.count, isNested(blocks[index].raw) {
                let child = blocks[index]
                // A paragraph can contain both indented and unindented lines.
                // Its ownership is ambiguous, so leave this group in place.
                guard preservingRow.map(child.lines.contains) != true,
                      child.raw.split(whereSeparator: \.isNewline).allSatisfy({ $0.allSatisfy(\.isWhitespace) || isNested($0) }) else {
                    item.canMove = false
                    break
                }
                item.lines = item.row..<child.lines.upperBound
                index += 1
            }
            group.append(item)
        }
        if group.count > 1 { groups.append(group) }
        return groups
    }

    private static func indentation(of line: some StringProtocol) -> Substring {
        Substring(line.prefix { $0 == " " || $0 == "\t" })
    }

    public var tableRows: [[String]] {
        guard kind == .table else { return [] }
        return text.components(separatedBy: "\n").enumerated().filter { $0.offset != 1 }.map { line in
            MarkdownTable.splitRow(line.element).map(MarkdownTable.decodeCell)
        }
    }

    public static func table(_ rows: [[String]]) -> String {
        guard let headings = rows.first, !headings.isEmpty else { return "" }
        func row(_ cells: [String]) -> String {
            MarkdownTable.serializeRow(cells.map { MarkdownTable.encodeCell($0, lineBreak: " ") })
        }
        return ([row(headings), row(headings.map { _ in "---" })] + rows.dropFirst().map(row)).joined(separator: "\n")
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        line.contains("|") && MarkdownTable.splitRow(line).allSatisfy {
            let dash = $0.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return dash.count >= 3 && dash.allSatisfy { $0 == "-" }
        }
    }

    private static func structure(_ line: String) -> (Kind, String)? {
        // Trailing spaces are part of the editable text. Dropping them makes
        // a native editor lose the space before the next typed character.
        let trimmed = String(line.drop(while: { $0 == " " || $0 == "\t" }))
        guard let first = trimmed.first else { return nil }
        let dividerPrefix = first == "*" || first.unicodeScalars.first.map { CharacterSet.whitespaces.contains($0) } == true
        if dividerPrefix, trimmed.trimmingCharacters(in: .whitespaces) == "***" { return (.divider, "") }
        if first == "#", let match = trimmed.firstMatch(of: /^(#{1,6}) (.*)$/) {
            return (.heading(match.1.count), String(match.2))
        }
        if first == "-" || first == "+" || first == "*" {
            if let match = trimmed.firstMatch(of: /^[-+*][ \t]+\[([ xX])\](?:[ \t](.*))?$/) {
                return (.checklist(match.1 != " "), String(match.2 ?? ""))
            }
            if let match = trimmed.firstMatch(of: /^[-+*](?: (.*))?$/) {
                return (.bullet, String(match.1 ?? ""))
            }
        }
        if first.isNumber, let match = trimmed.firstMatch(of: /^\d+[.)](?: (.*))?$/) {
            return (.ordered, String(match.1 ?? ""))
        }
        if trimmed == ">" { return (.quote, "") }
        if trimmed.hasPrefix("> ") { return (.quote, String(trimmed.dropFirst(2))) }
        return nil
    }
}

public struct SpeechFragment: Equatable, Sendable {
    public let section: String
    public let text: String
    public let isCue: Bool

    public static func from(markdown: String, title: String) -> [Self] {
        var section = title
        var output: [Self] = []
        for block in MarkdownBlock.parse(markdown) {
            if case .heading = block.kind {
                section = MarkdownPlainText.inline(block.text)
                continue
            }
            let visible: String = switch block.kind {
            case .code: block.text
            case .table: block.tableRows.map { $0.map(MarkdownPlainText.inline).joined(separator: " · ") }.joined(separator: "\n")
            case .divider: ""
            default: MarkdownPlainText.inline(block.text)
            }
            let text = visible.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let cue = text.hasPrefix("[") && text.hasSuffix("]")
            var remaining = text[...]
            while remaining.count > 230 {
                let end = remaining.index(remaining.startIndex, offsetBy: 230)
                let prefix = remaining[..<end]
                let delimiter = prefix.lastIndex(where: { ".!?…".contains($0) })
                    ?? prefix.lastIndex(where: \.isWhitespace)
                let split = delimiter.map { remaining.index(after: $0) } ?? end
                output.append(Self(section: section, text: remaining[..<split].trimmingCharacters(in: .whitespaces), isCue: cue))
                remaining = remaining[split...].drop(while: \.isWhitespace)
            }
            if !remaining.isEmpty { output.append(Self(section: section, text: String(remaining), isCue: cue)) }
        }
        return output
    }
}
