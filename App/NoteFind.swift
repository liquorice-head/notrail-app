import NotesCore
import SwiftUI

enum NoteFindLocation: Hashable {
    case title
    case block(Int)
    case cell(Int, Int, Int)

    var block: NoteFindLocation {
        if case .cell(let block, _, _) = self { return .block(block) }
        return self
    }

    var order: (Int, Int, Int) {
        switch self {
        case .title: (-1, 0, 0)
        case .block(let block): (block, 0, 0)
        case .cell(let block, let row, let column): (block, row, column)
        }
    }
}

@MainActor
struct NoteFind {
    struct Match: Equatable {
        let location: NoteFindLocation
        let range: NSRange
        let fraction: CGFloat
    }

    private var document: [(NoteFindLocation, NSString)] = []
    private var byLocation: [NoteFindLocation: [Int]] = [:]
    private let sourceTitle: String
    private let sourceBody: String
    private let sourceTitleInBody: Bool
    private let blocks: [MarkdownBlock]
    private struct InlineText {
        let source: String
        let rendered: AttributedString
    }
    private struct TableRows {
        let source: String
        let rows: [[String]]
    }
    private var inlineText: [NoteFindLocation: InlineText] = [:]
    private var tables: [Int: TableRows] = [:]
    private let preparedBodyTitle: MarkdownBlock?
    let sourceLines: [String]?
    private(set) var query = ""
    private(set) var matches: [Match] = []
    private(set) var index = 0

    var active: Match? { matches.indices.contains(index) ? matches[index] : nil }

    init(note: Note, markdown: Bool) {
        sourceTitle = note.title
        sourceBody = markdown ? note.frontMatterProjection.source : note.body
        sourceTitleInBody = note.titleInBody == true
        let parsed = !markdown || note.titleInBody == true ? MarkdownBlock.parse(sourceBody) : []
        blocks = markdown ? [] : parsed
        sourceLines = markdown ? sourceBody.components(separatedBy: "\n") : nil
        preparedBodyTitle = Self.resolveBodyTitle(in: note, blocks: parsed)
        if !sourceTitleInBody { document.append((.title, note.title as NSString)) }
        if let sourceLines {
            document.append(contentsOf: sourceLines.enumerated().map { row, line in
                (.block(row), line as NSString)
            })
            return
        }
        for block in blocks {
            switch block.kind {
            case .table:
                let rows = block.tableRows
                tables[block.id] = TableRows(source: block.raw, rows: rows)
                for (row, cells) in rows.enumerated() {
                    for (column, cell) in cells.enumerated() {
                        let location = NoteFindLocation.cell(block.id, row, column)
                        let rendered = NoteInlineText.render(cell)
                        inlineText[location] = InlineText(source: cell, rendered: rendered)
                        document.append((location, String(rendered.characters) as NSString))
                    }
                }
            case .code:
                document.append((.block(block.id), block.text as NSString))
            case .divider:
                break
            default:
                let rendered = NoteInlineText.render(block.text)
                inlineText[.block(block.id)] = InlineText(source: block.text, rendered: rendered)
                document.append((.block(block.id), String(rendered.characters) as NSString))
            }
        }
    }

    mutating func search(_ query: String) {
        self.query = query
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        matches.removeAll(keepingCapacity: true)
        byLocation.removeAll(keepingCapacity: true)
        index = 0
        guard !term.isEmpty else { return }

        for (location, text) in document {
            var start = 0
            let length = text.length
            while start < length {
                let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive],
                                       range: NSRange(location: start, length: length - start))
                guard range.location != NSNotFound, range.length > 0 else { break }
                let fraction = (CGFloat(range.location) + CGFloat(range.length) / 2) / CGFloat(length)
                byLocation[location, default: []].append(matches.count)
                matches.append(Match(location: location, range: range, fraction: fraction))
                start = NSMaxRange(range)
            }
        }
    }

    mutating func move(_ direction: Int) {
        guard !matches.isEmpty else { return }
        index = (index + direction + matches.count) % matches.count
    }

    func represents(_ note: Note) -> Bool {
        let body = sourceLines == nil ? note.body : note.frontMatterProjection.source
        return Self.identicalSource(sourceTitle, note.title) && Self.identicalSource(sourceBody, body)
            && sourceTitleInBody == (note.titleInBody == true)
    }

    func cachedBlocks(for note: Note) -> [MarkdownBlock]? {
        guard sourceLines == nil, represents(note) else { return nil }
        return blocks
    }

    /// Rich Markdown only; code blocks use their plain-text renderer.
    func cachedInlineText(_ source: String, at location: NoteFindLocation) -> AttributedString? {
        guard let cached = inlineText[location], Self.identicalSource(cached.source, source) else { return nil }
        return cached.rendered
    }

    func cachedTableRows(for block: MarkdownBlock) -> [[String]]? {
        guard block.kind == .table, let cached = tables[block.id],
              Self.identicalSource(cached.source, block.raw) else { return nil }
        return cached.rows
    }

    func bodyTitleBlock(for note: Note) -> MarkdownBlock? {
        if represents(note) { return preparedBodyTitle }
        let parsed = sourceLines != nil && note.titleInBody == true ? MarkdownBlock.parse(note.frontMatterProjection.source) : nil
        return Self.resolveBodyTitle(in: note, blocks: parsed)
    }

    static func resolveBodyTitle(in note: Note, blocks: [MarkdownBlock]? = nil) -> MarkdownBlock? {
        guard note.titleInBody == true,
              let first = (blocks ?? MarkdownBlock.parse(note.body)).first(where: { $0.kind != .divider }),
              first.kind != .table, NoteAttachmentReference.id(in: first.text) == nil,
              !(first.kind == .code ? first.text : String(NoteInlineText.render(first.text).characters)).isEmpty else { return nil }
        return first
    }

    private static func identicalSource(_ lhs: String, _ rhs: String) -> Bool {
        guard lhs.utf8.count == rhs.utf8.count else { return false }
        let contiguousComparison = lhs.utf8.withContiguousStorageIfAvailable { left in
            rhs.utf8.withContiguousStorageIfAvailable { right in
                left.baseAddress == right.baseAddress || left.elementsEqual(right)
            }
        }
        if let equal = contiguousComparison ?? nil { return equal }
        return lhs.utf8.elementsEqual(rhs.utf8)
    }

    mutating func selectNext(after replaced: Match, inserting value: String) {
        let end = replaced.range.location + value.utf16.count
        index = matches.firstIndex { match in
            match.location.order > replaced.location.order
                || (match.location == replaced.location && match.range.location >= end)
        } ?? 0
    }

    func replacing(in note: Note, with value: String, all: Bool) -> Note? {
        guard represents(note), let active else { return nil }
        let targets = Dictionary(grouping: all ? matches : [active], by: \.location)
        var updated = note
        if let titleMatches = targets[.title] {
            updated.title = replacingPlain(note.title, ranges: titleMatches.map(\.range), with: value)
        }
        if var lines = sourceLines {
            for (location, hits) in targets {
                if case .block(let row) = location {
                    lines[row] = replacingPlain(lines[row], ranges: hits.map(\.range), with: value)
                }
            }
            let edit = note.frontMatterProjection.editingSource(lines.joined(separator: "\n"), displayedSource: sourceBody)
            updated.body = edit.body
            updated.automaticFrontMatterUpdated = edit.automaticUpdated
            updated.hiddenFrontMatterDates = edit.hiddenDates
            updated.hasIncompleteFrontMatter = edit.incomplete
        } else {
            let lines = note.body.components(separatedBy: "\n")
            var output: [String] = []
            var start = 0
            let changedBlocks = Set(targets.keys.map(\.block))
            for block in blocks where changedBlocks.contains(.block(block.id)) {
                let replacement: String
                if block.kind == .table {
                    guard let table = replacingTable(block, matches: targets, with: value) else { return nil }
                    replacement = table
                } else {
                    guard let hits = targets[.block(block.id)] else { return nil }
                    var edit = NoteCanvasEdit(block: block, body: note.body, blocks: blocks)
                    guard let text = replacingRich(edit.text, matches: hits, with: value) else { return nil }
                    guard text != edit.text else { continue }
                    var source = block.rawWithoutLayoutOrChecklistReminder
                    let inline = block.kind != .code
                        ? replacingInlineSource(block.text, with: value, matches: hits, expected: text) : nil
                    edit.text = text
                    if let inline, block.checklistReminder == nil || !inline.contains(where: \.isNewline),
                       let content = source.range(of: block.text, options: [.backwards, .literal]) {
                        source.replaceSubrange(content, with: inline)
                        if let reminder = block.checklistReminder { source = reminder.applying(to: source) }
                        source = block.layout.applying(to: source)
                    } else {
                        source = edit.markdown
                    }
                    replacement = block.kind == .paragraph ? literalParagraph(source) : source
                }
                output.append(contentsOf: lines[start..<block.lines.lowerBound])
                output.append(contentsOf: replacement.components(separatedBy: "\n"))
                start = block.lines.upperBound
            }
            output.append(contentsOf: lines[start...])
            updated.body = output.joined(separator: "\n")
        }
        return updated
    }

    private func replacingPlain(_ text: String, ranges: [NSRange], with value: String) -> String {
        let source = text as NSString
        var result = ""
        var start = 0
        for range in ranges {
            result += source.substring(with: NSRange(location: start, length: range.location - start))
            result += value
            start = NSMaxRange(range)
        }
        return result + source.substring(from: start)
    }

    private func replacingInlineSource(_ source: String, with value: String, matches: [Match],
                                       expected: AttributedString) -> String? {
        let indexed = NoteInlineText.render(source, sourcePositions: true)
        let original = source as NSString
        var mapped: [NSRange] = []
        for run in indexed.runs {
            let visible = NSRange(run.range, in: indexed)
            while mapped.count < matches.count, NSMaxRange(matches[mapped.count].range) <= NSMaxRange(visible) {
                let range = matches[mapped.count].range
                guard range.location >= visible.location, let position = run.markdownSourcePosition,
                      let sourcePosition = NSRange(position, in: source) else { return nil }
                let raw = NSRange(location: sourcePosition.location, length: visible.length)
                guard NSMaxRange(raw) <= original.length,
                      original.substring(with: raw).utf16.elementsEqual(String(indexed[run.range].characters).utf16)
                else { return nil }
                let location = raw.location + range.location - visible.location
                if let previous = mapped.last, location < NSMaxRange(previous) { return nil }
                mapped.append(NSRange(location: location, length: range.length))
            }
        }
        guard mapped.count == matches.count else { return nil }
        let edited = replacingPlain(source, ranges: mapped, with: NoteInlineText.escaped(value))
        guard NoteInlineText.render(edited, forEditing: true) == expected else { return nil }
        return edited
    }

    private func replacingRich(_ text: AttributedString, matches: [Match], with value: String) -> AttributedString? {
        let plain = String(text.characters)
        var result = AttributedString()
        var start = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: text),
                  let upper = AttributedString.Index(range.upperBound, within: text) else { return nil }
            result.append(AttributedString(text[start..<lower]))
            let matched = AttributedString(text[lower..<upper])
            let inserted = String(matched.characters).utf16.elementsEqual(value.utf16)
                ? matched : AttributedString(value, attributes: matched.runs.first?.attributes ?? AttributeContainer())
            result.append(inserted)
            start = upper
        }
        result.append(AttributedString(text[start...]))
        return result
    }

    private func replacingTable(_ block: MarkdownBlock, matches: [NoteFindLocation: [Match]], with value: String) -> String? {
        var cells = block.tableRows
        var changedRows = Set<Int>()
        for row in cells.indices {
            for column in cells[row].indices {
                guard let hits = matches[.cell(block.id, row, column)] else { continue }
                let text = NoteInlineText.render(cells[row][column], forEditing: true)
                guard let replacement = replacingRich(text, matches: hits, with: value) else { return nil }
                guard replacement != text else { continue }
                cells[row][column] = replacingInlineSource(cells[row][column], with: value, matches: hits,
                                                           expected: replacement) ?? NoteInlineText.markdown(replacement)
                changedRows.insert(row == 0 ? 0 : row + 1)
            }
        }
        let rendered = MarkdownBlock.table(cells).components(separatedBy: "\n")
        var source = block.raw.components(separatedBy: "\n")
        for row in changedRows { source[row] = rendered[row] }
        return source.joined(separator: "\n")
    }

    private func literalParagraph(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            guard let marker = line.firstMatch(of: /^[ \t]*(#{1,6}|[-+]|[0-9]+[.)])[ ]/)?.1 else { return line }
            var escaped = line
            escaped.insert("\\", at: line.index(before: marker.endIndex))
            return escaped
        }.joined(separator: "\n")
    }

    func highlighting(_ text: AttributedString, at location: NoteFindLocation,
                      activeBackground: Color = .yellow.opacity(0.85)) -> AttributedString {
        guard let indices = byLocation[location] else { return text }
        var output = text
        let plain = String(text.characters)
        for offset in indices {
            guard let range = Range(matches[offset].range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: output),
                  let upper = AttributedString.Index(range.upperBound, within: output) else { continue }
            output[lower..<upper].backgroundColor = offset == index ? activeBackground : .yellow.opacity(0.34)
            if offset == index {
                output[lower..<upper].foregroundColor = .black
            }
        }
        return output
    }
}

enum NoteFindField: Hashable { case query, replacement }

struct NoteFindBar: View {
    @Binding var query: String
    let focused: FocusState<NoteFindField?>.Binding
    let index: Int
    let count: Int
    let move: (Int) -> Void
    let replace: (String, Bool) -> Void
    let close: () -> Void
    @State private var showReplace = false
    @State private var replacement = ""

    var body: some View {
        VStack(spacing: 0) {
            searchRow
            if showReplace {
                Divider().padding(.horizontal, 10)
                replacementRow
            }
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: AppLayout.cornerRadius))
        .task { focused.wrappedValue = .query }
    }

    private var searchRow: some View {
        HStack(spacing: 5) {
            icon(showReplace ? "Hide Replace" : "Show Replace",
                 symbol: showReplace ? "chevron.down" : "chevron.right") {
                showReplace.toggle()
                if showReplace, !query.isEmpty {
                    focused.wrappedValue = .replacement
                } else if focused.wrappedValue == .replacement {
                    focused.wrappedValue = .query
                }
            }
            .accessibilityIdentifier("note-find-toggle-replace")
            TextField("Find in Note", text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused(focused, equals: .query)
                .accessibilityIdentifier("note-find-query")
                .submitLabel(.search)
                .onSubmit { move(1) }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(count == 0 ? "No Matches" : "\(index + 1) of \(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("note-find-count")
            }
            HStack(spacing: 0) {
                icon("Previous Match", symbol: "chevron.up") { move(-1) }
                    .accessibilityIdentifier("note-find-previous")
                icon("Next Match", symbol: "chevron.down") { move(1) }
                    .accessibilityIdentifier("note-find-next")
            }
            .disabled(count == 0)
            icon("Close Search", symbol: "xmark", action: close)
                .accessibilityIdentifier("note-find-close")
        }
    }

    private var replacementRow: some View {
        HStack(spacing: 10) {
            TextField("Replace With", text: $replacement)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused(focused, equals: .replacement)
                .accessibilityIdentifier("note-find-replacement")
                .onSubmit { if count > 0 { replace(replacement, false) } }
            Button("Replace") { replace(replacement, false) }
                .accessibilityIdentifier("note-find-replace")
                .disabled(count == 0)
            Button("Replace All") { replace(replacement, true) }
                .accessibilityIdentifier("note-find-replace-all")
                .disabled(count == 0)
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
    }

    private func icon(_ label: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
                .frame(width: 36, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
