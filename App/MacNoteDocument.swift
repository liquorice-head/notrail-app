import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
typealias NoteNativeFont = NSFont
typealias NoteNativeColor = NSColor
#else
import UIKit
typealias NoteNativeFont = UIFont
typealias NoteNativeColor = UIColor
#endif

struct MacNoteEditorRequest {
    let id = UUID()
    var row: Int?
    var range: NSRange
    var focus = true
    var destinationHighlight = false

    func destinationLine(in text: NSString) -> NSRange? {
        let location = range.location
        guard range.length == 0, location >= 0, location < text.length else { return nil }
        var lineStart = location
        var contentEnd = location
        text.getLineStart(&lineStart, end: nil, contentsEnd: &contentEnd, for: NSRange(location: location, length: 0))
        guard contentEnd > lineStart else { return nil }
        return NSRange(location: lineStart, length: contentEnd - lineStart)
    }
}

/// One selectable document, with a map back to the original Markdown blocks.
/// Untouched blocks keep their exact source, including layout and inline markup.
@MainActor
struct MacNoteDocument {
    struct Part {
        let block: MarkdownBlock
        let range: NSRange
        let content: NSRange
        let text: AttributedString
        let placeholder: Bool
        var attachmentID: UUID? = nil

        var supportsInlineFormatting: Bool {
            attachmentID == nil && block.kind != .code && block.kind != .table && block.kind != .divider
        }
    }

    private(set) var source: String
    let excludesBodyTitle: Bool
    let parts: [Part]
    let attributed: NSAttributedString
    private var frontMatter: MarkdownFrontMatter?
    private let renderFontSizes: [CGFloat]

    init(_ source: String, images: [UUID: CGImage] = [:], hidden: Set<UUID> = [], excludingBodyTitle: Bool = true,
         reusing previous: MacNoteDocument? = nil) {
        excludesBodyTitle = excludingBodyTitle
        self.source = source
        frontMatter = MarkdownFrontMatter.parse(source)
        // A keystroke changes one or a few blocks. Keep the rendered contents of
        // untouched blocks while still parsing the entire source for structure.
        // Dynamic Type changes invalidate the native-font cache. Native semantic
        // colors remain dynamic; attachments are always rebuilt from current images.
        let fontSizes = [NoteNativeFont.TextStyle.footnote, .body, .title3, .title2, .title1, .headline]
            .map { NoteNativeFont.preferredFont(forTextStyle: $0).pointSize }
        renderFontSizes = fontSizes
        let reusable = previous.flatMap { $0.renderFontSizes == fontSizes ? $0 : nil }
        let previousParts = Dictionary(grouping: reusable?.parts.filter { !$0.placeholder && $0.attachmentID == nil } ?? [],
                                       by: { $0.block.raw })
        let output = NSMutableAttributedString(string: "")
        let sourceLines = source.components(separatedBy: "\n")
        var parts: [Part] = []
        var blocks: [(MarkdownBlock, Bool)] = []
        var row = frontMatter?.lineCount ?? 0
        for block in MarkdownBlock.parse(source) {
            while row < block.lines.lowerBound { blocks.append((.emptyParagraph(at: row), true)); row += 1 }
            blocks.append((block, false))
            row = block.lines.upperBound
        }
        while row < sourceLines.count { blocks.append((.emptyParagraph(at: row), true)); row += 1 }
        for (block, placeholder) in blocks {
            if !parts.isEmpty { output.append(NSAttributedString(string: "\n")) }
            let start = output.length
            if !placeholder, let previous = reusable,
               let cached = previousParts[block.raw]?.first(where: {
                   $0.block.raw.utf8.elementsEqual(block.raw.utf8)
                       && $0.block.kind == block.kind && $0.block.text == block.text && $0.block.layout == block.layout
               }) {
                output.append(previous.attributed.attributedSubstring(from: cached.range))
                let range = NSRange(location: start, length: cached.range.length)
                let content = NSRange(location: start + cached.content.location - cached.range.location,
                                      length: cached.content.length)
                parts.append(Part(block: block, range: range, content: content, text: cached.text, placeholder: false))
                continue
            }
            let prefix: String = switch block.kind {
            case .bullet: (NoteInlineText.listMarker(in: block.text) ?? "•") + "  "
            case .ordered: String(block.raw.drop(while: \.isWhitespace).prefix { !$0.isWhitespace }) + "  "
            case .checklist(let done): done ? "☑  " : "☐  "
            case .quote: "│  "
            default: ""
            }
            output.append(NSAttributedString(string: prefix))
            let contentStart = output.length
            let attachmentID = block.kind == .paragraph ? NoteAttachmentReference.id(in: block.text) : nil
            let text: AttributedString
            if attachmentID != nil { text = AttributedString("\u{FFFC}") }
            else if placeholder {
                let line = sourceLines[block.id]
                text = AttributedString(line.hasSuffix("\r") ? String(line.dropLast()) : line)
            }
            else {
                text = switch block.kind {
                case .code: AttributedString(block.text)
                case .table: Self.tableText(block.tableRows)
                case .divider: AttributedString("────────")
                default: NoteInlineText.render(block.text, forEditing: true)
                }
            }
            let native: NSAttributedString
            if let attachmentID {
                native = NSAttributedString(attachment: NoteTextAttachment(id: attachmentID,
                    caption: NoteTextAttachment.caption(in: block.text), image: images[attachmentID], hidden: hidden.contains(attachmentID)))
            } else { native = Self.native(text, kind: block.kind) }
            output.append(native)
            let range = NSRange(location: start, length: output.length - start)
            let content = NSRange(location: contentStart, length: native.length)
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 11
            style.lineHeightMultiple = switch block.layout.spacing {
            case .single: 1
            case .oneAndAHalf: 1.5
            case .double: 2
            }
            style.alignment = switch block.layout.alignment {
            case .left: .left
            case .center: .center
            case .right: .right
            }
            let indent = Self.paragraphIndent(for: block)
            style.firstLineHeadIndent = indent
            style.headIndent = indent + (prefix.isEmpty ? 0 : 25)
            output.addAttribute(.paragraphStyle, value: style, range: range)
            if !prefix.isEmpty {
                output.addAttributes([.font: NoteNativeFont.systemFont(ofSize: 17), .foregroundColor: Self.secondaryTextColor],
                                     range: NSRange(location: start, length: prefix.utf16.count))
            }
            parts.append(Part(block: block, range: range, content: content, text: text, placeholder: placeholder, attachmentID: attachmentID))
        }
        self.parts = parts
        attributed = output
    }

    /// A managed timestamp can change source bytes without changing anything in
    /// the native text buffer, including attachment instances and selected ranges.
    mutating func adoptFrontMatterSource(_ source: String) -> Bool {
        guard let current = frontMatter, let next = MarkdownFrontMatter.parse(source),
              next.lineCount == current.lineCount,
              next.prefix.utf8.count == current.prefix.utf8.count,
              next.prefix.utf16.count == current.prefix.utf16.count,
              (next.prefix.utf8.last == 10) == (current.prefix.utf8.last == 10),
              next.body.utf8.elementsEqual(current.body.utf8) else { return false }
        self.source = source
        frontMatter = next
        return true
    }

    static func paragraphIndent(for block: MarkdownBlock) -> CGFloat {
        let rawIndent: Int = switch block.kind {
        case .bullet, .ordered, .checklist, .quote, .heading:
            block.raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        default: 0
        }
        return CGFloat(block.layout.indent * 20 + rawIndent * 10)
    }

    var bodyTitlePart: Part? {
        guard let first = parts.first(where: { !$0.placeholder && $0.block.kind != .divider }),
              first.attachmentID == nil, first.block.kind != .table, first.content.length > 0 else { return nil }
        return first
    }

    func part(at location: Int) -> Part? {
        parts.first { location >= $0.range.location && location <= NSMaxRange($0.range) } ?? parts.last
    }

    func selection(_ range: NSRange) -> (block: MarkdownBlock, text: AttributedString, range: NSRange)? {
        guard let part = part(at: range.location), range.location >= part.content.location,
              NSMaxRange(range) <= NSMaxRange(part.content), !part.placeholder, part.attachmentID == nil,
              part.block.kind != .table, part.block.kind != .divider else { return nil }
        return (part.block, part.text, NSRange(location: range.location - part.content.location, length: range.length))
    }

    func replacing(_ range: NSRange, with replacement: String, typingEdit: NoteCanvasEdit? = nil,
                   typingAttributes: AttributeContainer? = nil,
                   richReplacement: AttributedString? = nil) -> (body: String, caret: Int)? {
        guard range.location != NSNotFound, range.location >= 0, NSMaxRange(range) <= attributed.length else { return nil }
        guard let first = part(at: range.location), let last = part(at: NSMaxRange(range)) else {
            // A front matter block closed at EOF has no visible paragraph yet.
            var edit = NoteCanvasEdit(block: nil, body: source, blocks: [])
            if let typingEdit, typingEdit.savedBody.utf8.elementsEqual(source.utf8) {
                edit.kind = typingEdit.kind
                edit.layout = typingEdit.layout
            }
            let text = richReplacement ?? AttributedString(replacement, attributes: typingAttributes ?? AttributeContainer())
            let prose = Self.serialized(edit, text: text)
            let body = frontMatter?.replacingBody(with: prose) ?? prose
            return (body, MacNoteDocument(body, reusing: self).attributed.length)
        }
        // Never serialize an unselected table as its rendered tab-delimited
        // text. Keep its boundary and apply the edit on the prose side.
        let afterTable = first.block.kind == .table && range.location == NSMaxRange(first.range)
        let beforeTable = last.block.kind == .table && NSMaxRange(range) == last.range.location
        if range.length > 0, afterTable || beforeTable {
            let lower = range.location + (afterTable ? 1 : 0)
            let upper = NSMaxRange(range) - (beforeTable ? 1 : 0)
            let deleting = replacement.isEmpty && richReplacement == nil
            if deleting, (afterTable || range.location == first.range.location),
               (beforeTable || NSMaxRange(range) == NSMaxRange(last.range)) {
                let start = afterTable ? first.block.lines.upperBound : first.block.lines.lowerBound
                let end = beforeTable ? last.block.lines.lowerBound : last.block.lines.upperBound
                var lines = source.components(separatedBy: "\n")
                // Adjacent Markdown tables require an empty line between them.
                lines.replaceSubrange(start..<end, with: afterTable && beforeTable ? [""] : [])
                if start == lines.count, lines.last?.hasSuffix("\r") == true {
                    lines[lines.count - 1].removeLast()
                }
                return (lines.joined(separator: "\n"), range.location)
            }
            if deleting && lower == upper { return (source, range.location) }
            guard lower <= upper else { return nil }
            return replacing(NSRange(location: lower, length: upper - lower), with: replacement,
                             typingEdit: typingEdit, typingAttributes: typingAttributes, richReplacement: richReplacement)
        }
        // A selection ending at the next paragraph's start excludes that
        // paragraph. Deleting whole rows must retain its kind and check state.
        if replacement.isEmpty, range.length > 0, range.location == first.range.location,
           NSMaxRange(range) == last.range.location, last.block.id > first.block.id {
            var lines = source.components(separatedBy: "\n")
            lines.removeSubrange(first.block.id..<last.block.id)
            return (lines.joined(separator: "\n"), range.location)
        }
        let firstOffset = max(0, min(first.content.length, range.location - first.content.location))
        let lastOffset = max(0, min(last.content.length, NSMaxRange(range) - last.content.location))
        let firstText = NoteInlineText.editingAddressText(first.text)
        let lastText = first.block.id == last.block.id ? firstText : NoteInlineText.editingAddressText(last.text)
        guard let prefix = first.attachmentID == nil ? Self.slice(firstText, range: NSRange(location: 0, length: firstOffset)) : AttributedString(),
              let suffix = last.attachmentID == nil ? Self.slice(lastText, range: NSRange(location: lastOffset, length: last.content.length - lastOffset)) : AttributedString() else { return nil }
        let retainedImageBefore = first.attachmentID != nil && range.location >= NSMaxRange(first.content) ? first.block.raw + "\n\n" : ""
        let retainedImageAfter = last.attachmentID != nil && NSMaxRange(range) <= last.content.location ? "\n\n" + last.block.raw : ""
        var value = prefix
        let surroundingAttributes = prefix.runs.last?.attributes ?? suffix.runs.first?.attributes ?? AttributeContainer()
        var attributes = typingAttributes ?? surroundingAttributes
        // Toolbar context may lag behind native keystrokes. The current
        // document determines link continuation, including a newly typed URL.
        attributes.link = surroundingAttributes.link
        let inserted = richReplacement ?? AttributedString(replacement, attributes: attributes)
        value.append(inserted)
        value.append(suffix)
        var edit = NoteCanvasEdit(block: first.attachmentID == nil ? first.block : nil, body: source,
                                  blocks: parts.filter { !$0.placeholder }.map(\.block))
        edit.text = value
        if first.placeholder, let typingEdit, typingEdit.savedBody.utf8.elementsEqual(source.utf8) {
            edit.kind = typingEdit.kind
            edit.layout = typingEdit.layout
        }
        // Removing a marker removes the list/quote structure, not its text.
        if range.location < first.content.location && range.length > 0 { edit.kind = .paragraph }
        if first.block.kind == .divider || first.block.kind == .table { edit.kind = .paragraph }
        if first.text.characters.allSatisfy(\.isWhitespace), replacement == "\n",
           first.block.kind != .paragraph, first.block.kind != .code {
            edit.kind = .paragraph
            value = AttributedString()
        }
        // Inserting a row before all of an existing item's text leaves its
        // identity and completion state with that text.
        let reminderLine = first.block.checklistReminder != nil && first.block.id == last.block.id && firstOffset == 0
            && lastOffset == 0 && !suffix.characters.isEmpty
            ? inserted.characters.prefix(while: \.isNewline).count : 0
        var lines = source.components(separatedBy: "\n")
        let span = first.block.lines.lowerBound..<last.block.lines.upperBound
        let fragment = retainedImageBefore + Self.serialized(edit, text: value, reminderLine: reminderLine) + retainedImageAfter
        var replacementLines = fragment.components(separatedBy: "\n")
        if lines[span].contains(where: { $0.hasSuffix("\r") }) {
            for row in replacementLines.indices where row + 1 < replacementLines.count || lines[span].last?.hasSuffix("\r") == true {
                if !replacementLines[row].hasSuffix("\r") { replacementLines[row].append("\r") }
            }
        }
        lines.replaceSubrange(span, with: replacementLines)
        var body = lines.joined(separator: "\n")
        if case .ordered = edit.kind, replacement.contains("\n") || first.block.id != last.block.id {
            body = Self.renumbered(body, from: first.block.id)
        }
        let next = MacNoteDocument(body, reusing: self)
        // Filling a blank line can merge it into the preceding Markdown paragraph.
        // The preceding rendered text still ends at the original row's offset.
        let start = next.parts.first { $0.block.id == first.block.id }?.range.location ?? first.range.location
        var beforeCaret = prefix
        beforeCaret.append(inserted)
        let offset = MacNoteDocument(Self.serialized(edit, text: beforeCaret, reminderLine: reminderLine)).attributed.length
        return (body, min(next.attributed.length, start + MacNoteDocument(retainedImageBefore).attributed.length + offset))
    }

    func markdownFragment(in range: NSRange) -> String? {
        guard range.length > 0, range.location >= 0, NSMaxRange(range) <= attributed.length else { return nil }
        if range == NSRange(location: 0, length: attributed.length) { return frontMatter?.body ?? source }
        return parts.compactMap { part -> String? in
            let end = NSMaxRange(range)
            guard part.range.location < end, NSMaxRange(part.range) >= range.location else { return nil }
            if part.placeholder { return "" }
            if range.location <= part.range.location, end >= NSMaxRange(part.range) { return part.block.raw }
            let selected = NSIntersectionRange(range, part.content)
            guard selected.length > 0, let text = Self.slice(part.text, range: NSRange(location: selected.location - part.content.location, length: selected.length)) else { return nil }
            if range.location <= part.range.location {
                let edit = NoteCanvasEdit(block: part.block, body: source, blocks: [])
                return Self.serialized(edit, text: text)
            }
            return NoteInlineText.markdown(text)
        }.joined(separator: "\n")
    }

    func insertingAttachments(_ attachments: [Attachment], at location: Int?,
                              preservingTitle: Bool) -> (body: String, caret: Int) {
        let fragment = attachments.map { attachment in
            let name = NoteInlineText.escaped(attachment.name.components(separatedBy: .newlines).joined(separator: " "))
            return "[\(name)](attachment:\(attachment.id.uuidString))"
        }.joined(separator: "\n\n")
        guard !source.isEmpty else { return (fragment, MacNoteDocument(fragment).attributed.length) }

        let title = preservingTitle ? bodyTitlePart?.block : nil
        let lines = source.components(separatedBy: "\n")
        var row = lines.count
        if let location, (0...attributed.length).contains(location), let part = part(at: location) {
            let insideContent = location > part.content.location && location < NSMaxRange(part.content)
            if insideContent, part.block.kind == .paragraph, !part.placeholder, part.attachmentID == nil,
               part.block.id != title?.id,
               let split = pastingMarkdown(fragment, in: NSRange(location: location, length: 0)) {
                return split
            }
            // Keep structural blocks and the imported title intact.
            row = part.placeholder || location <= part.content.location ? part.block.lines.lowerBound : part.block.lines.upperBound
            if let title { row = max(row, title.lines.upperBound) }
        }
        if let last = parts.last(where: { !$0.placeholder })?.block, last.kind == .code,
           row >= last.lines.upperBound, Self.isUnclosedFence(last) {
            row = last.lines.lowerBound
        }
        let before = lines[..<row]
        let after = lines[row...]
        let needsSeparator: (String?) -> Bool = { line in
            line?.allSatisfy(\.isWhitespace) == false
        }
        var prefix = Array(before)
        if needsSeparator(before.last) { prefix.append("") }
        prefix.append(fragment)
        let inserted = prefix.joined(separator: "\n")
        if needsSeparator(after.first) { prefix.append("") }
        prefix.append(contentsOf: after)
        return (prefix.joined(separator: "\n"), MacNoteDocument(inserted).attributed.length)
    }

    private static func isUnclosedFence(_ block: MarkdownBlock) -> Bool {
        let lines = block.raw.components(separatedBy: "\n")
        let opening = lines[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let fence = opening.prefix { $0 == opening.first }
        let closing = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return lines.count == 1 || closing.count < fence.count || !closing.allSatisfy { $0 == opening.first }
    }

    func pastingMarkdown(_ markdown: String, in range: NSRange) -> (body: String, caret: Int)? {
        var fragment = MarkdownFrontMatter.body(in: markdown)
        guard range.location >= 0, NSMaxRange(range) <= attributed.length,
              !fragment.isEmpty || markdown.isEmpty else { return nil }
        if part(at: range.location)?.attachmentID != nil || part(at: NSMaxRange(range))?.attachmentID != nil {
            guard let removed = replacing(range, with: "") else { return nil }
            return MacNoteDocument(removed.body).pastingMarkdown(markdown, in: NSRange(location: removed.caret, length: 0))
        }
        if ChecklistReminder.mayExist(in: fragment) {
            // A cut can move a reminder intact. A copy of a row that still
            // exists in the destination must not claim the same identity.
            let retained = parts.filter { range.location > $0.range.location || NSMaxRange(range) < NSMaxRange($0.range) }
            var reminderIDs = Set(retained.compactMap { $0.block.checklistReminder?.id })
            var lines = fragment.components(separatedBy: "\n")
            for block in MarkdownBlock.parse(fragment) {
                if let id = block.checklistReminder?.id, !reminderIDs.insert(id).inserted {
                    lines[block.id] = block.layout.applying(to: block.rawWithoutLayoutOrChecklistReminder)
                }
            }
            fragment = lines.joined(separator: "\n")
        }
        if range == NSRange(location: 0, length: attributed.length) {
            let body = frontMatter?.replacingBody(with: fragment) ?? fragment
            return (body, MacNoteDocument(body, reusing: self).attributed.length)
        }
        if let first = part(at: range.location), let last = part(at: NSMaxRange(range)),
           first.text.characters.isEmpty, first.block.id == last.block.id {
            var lines = source.components(separatedBy: "\n")
            lines.replaceSubrange(first.block.lines, with: fragment.components(separatedBy: "\n"))
            let body = lines.joined(separator: "\n")
            return (body, first.range.location + MacNoteDocument(fragment).attributed.length)
        }
        let incoming = MarkdownBlock.parse(fragment)
        if fragment.contains("\n") || incoming.first?.kind != .paragraph || !NoteAttachmentReference.ids(in: fragment).isEmpty,
           let first = part(at: range.location), let last = part(at: NSMaxRange(range)) {
            let before = max(0, min(first.content.length, range.location - first.content.location))
            let after = max(0, min(last.content.length, NSMaxRange(range) - last.content.location))
            guard let prefix = Self.slice(first.text, range: NSRange(location: 0, length: before)),
                  let suffix = Self.slice(last.text, range: NSRange(location: after, length: last.content.length - after)) else { return nil }
            let edit = NoteCanvasEdit(block: first.block, body: source, blocks: [])
            let head = prefix.characters.isEmpty ? "" : Self.serialized(edit, text: prefix) + "\n\n"
            let keepTailReminder = first.block.id != last.block.id || prefix.characters.isEmpty
            let tail = suffix.characters.isEmpty ? "" : "\n\n" + Self.serialized(
                NoteCanvasEdit(block: last.block, body: source, blocks: []), text: suffix,
                reminderLine: keepTailReminder ? 0 : nil)
            var lines = source.components(separatedBy: "\n")
            let preceding = Array(lines[..<first.block.id])
            lines.replaceSubrange(first.block.lines.lowerBound..<last.block.lines.upperBound,
                                  with: (head + fragment + tail).components(separatedBy: "\n"))
            let beforeCaret = (preceding + (head + fragment).components(separatedBy: "\n")).joined(separator: "\n")
            return (lines.joined(separator: "\n"), MacNoteDocument(beforeCaret).attributed.length)
        }
        let rich = NoteInlineText.render(fragment, forEditing: true)
        return replacing(range, with: String(rich.characters), richReplacement: rich)
    }

    private static func renumbered(_ source: String, from row: Int) -> String {
        let blocks = MarkdownBlock.parse(source)
        guard let start = blocks.firstIndex(where: { $0.id == row }), blocks[start].kind == .ordered else { return source }
        let indentation = String(blocks[start].raw.prefix { $0 == " " || $0 == "\t" })
        var number = NoteCanvasEdit(block: blocks[start], body: source, blocks: blocks).firstListNumber
        var lines = source.components(separatedBy: "\n")
        for block in blocks.dropFirst(start + 1) {
            let prefix = String(block.raw.prefix { $0 == " " || $0 == "\t" })
            if prefix.count > indentation.count { continue }
            guard prefix == indentation, block.kind == .ordered else { break }
            if number < Int.max { number += 1 }
            let raw = lines[block.id].dropFirst(prefix.count)
            lines[block.id] = prefix + String(number) + raw.drop(while: \.isNumber)
        }
        return lines.joined(separator: "\n")
    }

    static func richText(_ native: NSAttributedString) -> AttributedString? {
        var result = AttributedString()
        var unsupported = false
        native.enumerateAttributes(in: NSRange(location: 0, length: native.length)) { attributes, range, _ in
            if attributes[.attachment] != nil { unsupported = true; return }
            var style = AttributeContainer()
            if let font = attributes[.font] as? NoteNativeFont {
                let traits = font.fontDescriptor.symbolicTraits
                let family = font.fontName.hasPrefix(".") ? nil : font.fontName
                NoteInlineText.setFont(pointSize: Double(font.pointSize), family: family,
                                       bold: Self.isBold(traits), italic: Self.isItalic(traits),
                                       monospaced: Self.isMonospaced(traits), in: &style)
            }
            if let color = attributes[.foregroundColor] as? NoteNativeColor, color != Self.textColor {
                style.foregroundColor = Color(color)
            }
            NoteInlineText.restoreNativeMetadata(attributes, in: &style)
            if let value = attributes[.underlineStyle] as? Int, value != 0 { style.underlineStyle = .single }
            if let value = attributes[.strikethroughStyle] as? Int, value != 0 { style.strikethroughStyle = .single }
            if let color = attributes[.backgroundColor] as? NoteNativeColor { style.backgroundColor = Color(color) }
            if let link = attributes[.link] as? URL { style.link = link }
            else if let link = attributes[.link] as? String { style.link = URL(string: link) }
            result.append(AttributedString((native.string as NSString).substring(with: range), attributes: style))
        }
        return unsupported ? nil : result
    }

    func attributes(in range: NSRange) -> [AttributeContainer] {
        parts.flatMap { part -> [AttributeContainer] in
            let selected = NSIntersectionRange(range, part.content)
            guard selected.length > 0, let text = Self.slice(part.text, range: NSRange(location: selected.location - part.content.location, length: selected.length)) else { return [] }
            return text.runs.map(\.attributes)
        }
    }

    func uniformPointSize(in range: NSRange) -> Double? {
        var sizes = Set<Double>()
        for part in parts where part.supportsInlineFormatting {
            let selected = NSIntersectionRange(part.content, range)
            guard selected.length > 0 else { continue }
            attributed.enumerateAttribute(.font, in: selected) { value, _, _ in
                if let font = value as? NoteNativeFont { sizes.insert(Double(font.pointSize)) }
            }
            if sizes.count > 1 { return nil }
        }
        return sizes.first
    }

    func formatting(_ range: NSRange, transform: (inout AttributeContainer) -> Void) -> String {
        var body = source
        for part in parts.reversed() where part.supportsInlineFormatting {
            let selected = NSIntersectionRange(range, part.content)
            var edit = NoteCanvasEdit(block: part.block, body: source, blocks: [])
            guard selected.length > 0,
                  let bounds = Range(NSRange(location: selected.location - part.content.location, length: selected.length), in: String(edit.text.characters)),
                  let lower = AttributedString.Index(bounds.lowerBound, within: edit.text),
                  let upper = AttributedString.Index(bounds.upperBound, within: edit.text) else { continue }
            var selection = AttributedTextSelection(range: lower..<upper)
            NoteInlineText.transform(&edit.text, selection: &selection, attributes: transform)
            body = part.block.replacing(in: body, with: Self.serialized(edit, text: edit.text))
        }
        return body
    }

    /// Paragraph formatting applies to every touched block, while inline markup,
    /// surrounding source and the user's selection remain attached to the text.
    func changingBlocks(_ range: NSRange, transform: (inout NoteCanvasEdit) -> Void) -> (body: String, range: NSRange)? {
        guard range.location >= 0, NSMaxRange(range) <= attributed.length else { return nil }
        let selected = parts.filter { part in
            if range.length == 0 { return self.part(at: range.location)?.block.id == part.block.id }
            return NSIntersectionRange(range, part.range).length > 0
        }.filter { $0.attachmentID == nil && $0.block.kind != .table && $0.block.kind != .divider }
        guard !selected.isEmpty else { return nil }
        var lines = source.components(separatedBy: "\n")
        var replacements: [(rows: Range<Int>, count: Int)] = []
        for part in selected.reversed() {
            var edit = NoteCanvasEdit(block: part.block, body: source, blocks: [])
            transform(&edit)
            let replacement = Self.serialized(edit, text: edit.text).components(separatedBy: "\n")
            lines.replaceSubrange(part.block.lines, with: replacement)
            replacements.append((part.block.lines, replacement.count))
        }
        let body = lines.joined(separator: "\n")
        let next = MacNoteDocument(body)
        func mapped(_ offset: Int) -> Int {
            guard let original = part(at: offset) else { return next.attributed.length }
            let newRow = original.block.id + replacements.filter { $0.rows.upperBound <= original.block.id }
                .reduce(0) { $0 + $1.count - $1.rows.count }
            guard let updated = next.parts.first(where: { $0.block.id == newRow }) else { return next.attributed.length }
            let relative = max(0, offset - original.content.location)
            return min(next.attributed.length, updated.content.location + relative)
        }
        let start = mapped(range.location)
        let end = mapped(NSMaxRange(range))
        return (body, NSRange(location: start, length: max(0, end - start)))
    }

    func indenting(_ range: NSRange, outdent: Bool) -> (body: String, range: NSRange)? {
        var selected = parts.filter { part in
            if range.length == 0 { return self.part(at: range.location)?.block.id == part.block.id }
            return NSIntersectionRange(range, part.range).length > 0
        }
        guard !selected.isEmpty, selected.allSatisfy({
            switch $0.block.kind { case .bullet, .ordered, .checklist: true; default: false }
        }) else { return nil }
        if outdent, selected.contains(where: { !$0.block.raw.hasPrefix(" ") && !$0.block.raw.hasPrefix("\t") }) {
            return (source, range)
        }
        var ids = Set(selected.map { $0.block.id })
        for parent in selected {
            let prefix = String(parent.block.raw.prefix { $0 == " " || $0 == "\t" })
            for child in parts where child.block.id > parent.block.id {
                if child.placeholder { continue }
                let indentation = String(child.block.raw.prefix { $0 == " " || $0 == "\t" })
                guard indentation.count > prefix.count, indentation.hasPrefix(prefix) else { break }
                switch child.block.kind {
                case .bullet, .ordered, .checklist: ids.insert(child.block.id)
                default: break
                }
            }
        }
        selected = parts.filter { ids.contains($0.block.id) }
        var lines = source.components(separatedBy: "\n")
        for part in selected {
            let raw = lines[part.block.id]
            if outdent {
                let count = raw.hasPrefix("\t") ? 1 : raw.hasPrefix("  ") ? 2 : raw.hasPrefix(" ") ? 1 : 0
                lines[part.block.id] = String(raw.dropFirst(count))
            } else { lines[part.block.id] = "  " + raw }
        }
        // Indentation is paragraph layout, so visible string offsets stay stable.
        return (lines.joined(separator: "\n"), range)
    }

    private static func serialized(_ original: NoteCanvasEdit, text: AttributedString, reminderLine: Int? = 0) -> String {
        var edit = original
        edit.text = text
        let plain = String(text.characters)
        let indentation = String(edit.original?.raw.prefix { $0 == " " || $0 == "\t" } ?? "")
        let inline = edit.textMatchesInitial && edit.original?.kind != .code
            ? edit.original?.text ?? "" : NoteInlineText.markdown(text)
        switch edit.kind {
        case .bullet, .ordered, .checklist:
            return inline.components(separatedBy: "\n").enumerated().map { index, line in
                let marker: String = switch edit.kind {
                case .ordered: "\(edit.listNumber(at: index)). "
                case .checklist(let done): index == (reminderLine ?? 0) && done ? "- [x] " : "- [ ] "
                default: "- "
                }
                return edit.formattedListLine(indentation + marker + line, preservingReminder: index == reminderLine)
            }.joined(separator: "\n")
        case .paragraph where plain.allSatisfy(\.isWhitespace): return inline
        case .heading(let level) where !plain.isEmpty && plain.allSatisfy({ $0 == " " || $0 == "\t" }):
            return indentation + String(repeating: "#", count: level) + " " + plain
        case .quote where !plain.isEmpty && plain.allSatisfy({ $0 == " " || $0 == "\t" }):
            return indentation + "> " + plain
        case .quote:
            return inline.components(separatedBy: "\n")
                .map { edit.layout.applying(to: indentation + "> " + $0) }.joined(separator: "\n")
        case .code:
            if !edit.markdown.isEmpty { return edit.markdown }
            let marker = edit.original?.raw.drop(while: \.isWhitespace).first == "~" ? "~~~" : "```"
            let language = edit.language.trimmingCharacters(in: .whitespacesAndNewlines)
                .filter { !$0.isNewline && $0 != "`" && $0 != "~" }
            return marker + language + "\n" + plain + "\n" + marker
        case .paragraph, .heading:
            if plain.allSatisfy(\.isNewline) { return plain }
            let leading = plain.prefix(while: \.isNewline).count
            let trailing = plain.reversed().prefix(while: \.isNewline).count
            return String(repeating: "\n", count: leading) + edit.markdown + String(repeating: "\n", count: trailing)
        default: return edit.markdown
        }
    }

    static func slice(_ text: AttributedString, range: NSRange) -> AttributedString? {
        let plain = String(text.characters)
        guard let bounds = Range(range, in: plain),
              let lower = AttributedString.Index(bounds.lowerBound, within: text),
              let upper = AttributedString.Index(bounds.upperBound, within: text) else { return nil }
        return AttributedString(text[lower..<upper])
    }

    static func tableText(_ rows: [[String]]) -> AttributedString {
        var text = AttributedString()
        for (row, cells) in rows.enumerated() {
            if row > 0 { text.append(AttributedString("\n")) }
            for (column, cell) in cells.enumerated() {
                if column > 0 { text.append(AttributedString("\t")) }
                let rendered = NoteInlineText.render(cell, forEditing: true)
                if rendered.characters.isEmpty { text.append(AttributedString("\u{200B}")) }
                else {
                    for run in rendered.runs {
                        let value = String(rendered[run.range].characters).replacingOccurrences(of: "\n", with: " ")
                        text.append(AttributedString(value, attributes: run.attributes))
                    }
                }
            }
        }
        return text
    }

    static func pointSize(in style: AttributeContainer, kind: MarkdownBlock.Kind) -> CGFloat {
        if let size = NoteInlineText.pointSize(in: style) { return CGFloat(size) }
        let textStyle: NoteNativeFont.TextStyle
        if case .heading(let level) = kind {
            textStyle = level == 1 ? .title1 : level == 2 ? .title2 : .headline
        } else {
            textStyle = switch NoteInlineText.size(in: style) {
            case .small: .footnote
            case .regular: .body
            case .large: .title3
            case .extraLarge: .title2
            }
        }
        return NoteNativeFont.preferredFont(forTextStyle: textStyle).pointSize
    }

    static func native(_ text: AttributedString, kind: MarkdownBlock.Kind) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        for run in text.runs {
            let string = String(text[run.range].characters)
            let style = run.attributes
            let size = pointSize(in: style, kind: kind)
            var font: NoteNativeFont = switch kind {
            case .heading: .systemFont(ofSize: size, weight: .semibold)
            case .code: .monospacedSystemFont(ofSize: size, weight: .regular)
            default: .systemFont(ofSize: size)
            }
            if let family = NoteInlineText.fontFamily(in: style), let custom = NoteNativeFont(name: family, size: size) { font = custom }
            if NoteInlineText.hasStyle(.monospaced, in: style) { font = .monospacedSystemFont(ofSize: size, weight: .regular) }
            if NoteInlineText.hasStyle(.bold, in: style) { font = Self.styled(font, bold: true) }
            if NoteInlineText.hasStyle(.italic, in: style) { font = Self.styled(font, italic: true) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font,
                .foregroundColor: run.foregroundColor.map(NoteNativeColor.init) ?? (run.link == nil ? Self.textColor : Self.linkColor)]
            if let alignment = NoteInlineText.alignment(in: style) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = switch alignment { case .left: .left; case .center: .center; case .right: .right }
                attributes[.paragraphStyle] = paragraph
            }
            attributes.merge(NoteInlineText.nativeMetadata(in: style), uniquingKeysWith: { _, new in new })
            if let link = run.link { attributes[.link] = link }
            if run.underlineStyle != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.strikethroughStyle != nil { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let color = run.backgroundColor { attributes[.backgroundColor] = NoteNativeColor(color) }
            result.append(NSAttributedString(string: string, attributes: attributes))
        }
        return result
    }
    static var textColor: NoteNativeColor {
        #if os(macOS)
        .labelColor
        #else
        .label
        #endif
    }

    static var linkColor: NoteNativeColor {
        #if os(macOS)
        .linkColor
        #else
        .link
        #endif
    }

    static var secondaryTextColor: NoteNativeColor {
        #if os(macOS)
        .secondaryLabelColor
        #else
        .secondaryLabel
        #endif
    }

    private static func styled(_ font: NoteNativeFont, bold: Bool = false, italic: Bool = false) -> NoteNativeFont {
        #if os(macOS)
        var result = font
        if bold { result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask) }
        if italic { result = NSFontManager.shared.convert(result, toHaveTrait: .italicFontMask) }
        return result
        #else
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        return font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
        #endif
    }

    #if os(macOS)
    private static func isBold(_ traits: NSFontDescriptor.SymbolicTraits) -> Bool { traits.contains(.bold) }
    private static func isItalic(_ traits: NSFontDescriptor.SymbolicTraits) -> Bool { traits.contains(.italic) }
    private static func isMonospaced(_ traits: NSFontDescriptor.SymbolicTraits) -> Bool { traits.contains(.monoSpace) }
    #else
    private static func isBold(_ traits: UIFontDescriptor.SymbolicTraits) -> Bool { traits.contains(.traitBold) }
    private static func isItalic(_ traits: UIFontDescriptor.SymbolicTraits) -> Bool { traits.contains(.traitItalic) }
    private static func isMonospaced(_ traits: UIFontDescriptor.SymbolicTraits) -> Bool { traits.contains(.traitMonoSpace) }
    #endif

}
