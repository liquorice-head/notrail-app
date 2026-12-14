import Foundation
import NotesCore
import SwiftUI

enum NoteMarkdownSyntax {
    enum Tone: Sendable {
        case delimiter, heading, link, code, metadata

        func color(dark: Bool) -> Color {
            let rgb: UInt32 = switch self {
            case .delimiter: dark ? 0xC7A5FF : 0x6234AD
            case .heading: dark ? 0x81B9FF : 0x0758A8
            case .link: dark ? 0x6ADBC8 : 0x00695E
            case .code: dark ? 0xFFBA88 : 0x9A3D13
            case .metadata: dark ? 0xA7DB87 : 0x426D29
            }
            return Color(red: Double(rgb >> 16) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        }
    }

    struct Span: Sendable {
        let range: NSRange
        let tone: Tone
    }

    private static let heading = regex(#"^[ \t]*(#{1,6})(?=[ \t]|$)"#)
    private static let structure = regex(#"^[ \t]*(?:(?:[-+*][ \t]+\[[ xX]\])|[-+*](?=[ \t]|$)|\d{1,9}[.)](?=[ \t]+)|(?:>[ \t]*)+)"#)
    private static let divider = regex(#"^[ \t]*(?:(?:\*[ \t]*){3,}|(?:_[ \t]*){3,}|(?:-[ \t]*){3,})$"#)
    private static let fence = regex(#"^[ \t]*([`]{3,}|~{3,})(.*)$"#)
    private static let property = regex(#"^[ \t]*(?:-[ \t]+)?([^:#]+?)(?=:[ \t]|:$)"#)
    private static let inline = regex(#"""
        \\[^\s]
        |<!--(?:(?!<!--|-->).)*+-->
        |(?<![`])([`]++)(?![`]).*?(?<![`])\1(?![`])
        |!?\[([^\[\]]++)\](\((?:[^()]++|\([^()]*+\))*+\)|\[[^\[\]]*+\])
        |(<(?:https?://|mailto:)[^<>\s]++>)
        |(?<!\*)(\*{1,3}+)(?!\*)|(?<!_)(_{1,3}+)(?!_)|(?<!~)(~~)(?!~)
        |(?<![\\|])\|(?!\|)
        """#, options: .allowCommentsAndWhitespace)

    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private struct Fence {
        let marker: NSRange
        let info: NSRange
        let value: String
        private let hasInfo: Bool

        init?(in line: String, range: NSRange) {
            guard let match = fence.firstMatch(in: line, range: range) else { return nil }
            let text = line as NSString
            marker = match.range(at: 1)
            info = match.range(at: 2)
            value = text.substring(with: marker)
            hasInfo = !text.substring(with: info).trimmingCharacters(in: .whitespaces).isEmpty
        }

        func closes(_ active: String) -> Bool { !hasInfo && value.hasPrefix(active) }
    }

    static func allowsChecklist(in source: String, at offset: Int) -> Bool {
        let yamlLength = MarkdownFrontMatter.parse(source)?.prefix.utf16.count ?? 0
        guard offset >= yamlLength else { return false }
        let text = source as NSString
        var active: String?
        visitLines(in: text) { range in
            guard range.location < offset else { return false }
            if range.location >= yamlLength, let match = Fence(in: text.substring(with: range), range: local(range)) {
                if let current = active {
                    if match.closes(current) { active = nil }
                } else {
                    active = match.value
                }
            }
            return true
        }
        return active == nil
    }

    static func spans(in source: String) -> [Span] {
        var spans: [Span] = []
        let yamlLength = MarkdownFrontMatter.parse(source)?.prefix.utf16.count ?? 0
        let text = source as NSString
        var openFence: String?
        visitLines(in: text) { range in
            guard !Task.isCancelled else { return false }
            guard range.length > 0 else { return true }
            let line = text.substring(with: range)
            let full = local(range)
            func add(_ token: NSRange, _ tone: Tone) {
                guard token.location != NSNotFound, token.length > 0 else { return }
                spans.append(Span(range: NSRange(location: range.location + token.location, length: token.length), tone: tone))
            }
            if range.location < yamlLength {
                if range.location == 0 || line == "---" {
                    add(full, .delimiter)
                } else if let key = property.firstMatch(in: line, range: full) {
                    add(key.range(at: 1), .metadata)
                }
                return true
            }
            if let match = Fence(in: line, range: full) {
                if let active = openFence {
                    if match.closes(active) {
                        openFence = nil
                        add(match.marker, .delimiter)
                    } else {
                        add(full, .code)
                    }
                } else {
                    openFence = match.value
                    add(match.marker, .delimiter)
                    add(match.info, .code)
                }
                return true
            }
            if openFence != nil {
                add(full, .code)
                return true
            }
            if let match = heading.firstMatch(in: line, range: full) {
                add(full, .heading)
                add(match.range(at: 1), .delimiter)
            } else if divider.firstMatch(in: line, range: full) != nil {
                add(full, .delimiter)
                return true
            } else if let match = structure.firstMatch(in: line, range: full) {
                add(match.range, .delimiter)
            }
            inlineSpans(in: line, range: full, add: add)
            return true
        }
        return spans
    }

    private static func inlineSpans(in line: String, range: NSRange, add: (NSRange, Tone) -> Void) {
        let characters = line as NSString
        var emphasis: [String: NSRange] = [:]
        for match in inline.matches(in: line, range: range) {
            let value = characters.substring(with: match.range)
            if value.hasPrefix("\\") { continue }
            if value.hasPrefix("<!--") { add(match.range, .metadata); continue }
            let marker = match.range(at: 1)
            if marker.location != NSNotFound {
                add(match.range, .code)
                add(marker, .delimiter)
                add(NSRange(location: NSMaxRange(match.range) - marker.length, length: marker.length), .delimiter)
            } else if match.range(at: 2).location != NSNotFound {
                add(match.range, .delimiter)
                add(match.range(at: 2), .link)
                let destination = match.range(at: 3)
                add(NSRange(location: destination.location + 1, length: destination.length - 2), .link)
            } else if match.range(at: 4).location != NSNotFound {
                add(match.range, .link)
            } else if value == "|" {
                add(match.range, .delimiter)
            } else {
                let start = match.range.location
                let end = NSMaxRange(match.range)
                let previous = start > 0 ? character(in: characters, at: start - 1) : nil
                let next = end < characters.length ? character(in: characters, at: end) : nil
                let isUnderscore = value.hasPrefix("_")
                let canOpen = next.map { !$0.isWhitespace } == true
                    && (!isUnderscore || previous.map { !$0.isLetter && !$0.isNumber } != false)
                let canClose = previous.map { !$0.isWhitespace } == true
                    && (!isUnderscore || next.map { !$0.isLetter && !$0.isNumber } != false)
                if canClose, let opening = emphasis.removeValue(forKey: value) {
                    add(opening, .delimiter)
                    add(match.range, .delimiter)
                } else if canOpen {
                    emphasis[value] = match.range
                }
            }
        }
    }

    private static func character(in source: NSString, at offset: Int) -> Character? {
        source.substring(with: source.rangeOfComposedCharacterSequence(at: offset)).first
    }

    private static func local(_ range: NSRange) -> NSRange { NSRange(location: 0, length: range.length) }

    private static func visitLines(in source: NSString, _ visit: (NSRange) -> Bool) {
        var offset = 0
        while offset < source.length {
            var lineEnd = 0
            var contentEnd = 0
            source.getLineStart(nil, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            guard visit(NSRange(location: offset, length: contentEnd - offset)) else { return }
            offset = lineEnd
        }
    }
}

@MainActor
final class NoteMarkdownSyntaxColoring {
    private var source: String?
    private var dark = false
    private var pending: Task<Void, Never>?

    func invalidate() {
        pending?.cancel()
        source = nil
    }

    func update(_ text: String, dark: Bool, apply: @escaping ([NoteMarkdownSyntax.Span]) -> Void) {
        guard source?.utf8.elementsEqual(text.utf8) != true || self.dark != dark else { return }
        invalidate()
        source = text
        self.dark = dark
        if text.utf16.count < 4_096 {
            apply(NoteMarkdownSyntax.spans(in: text))
            return
        }
        pending = Task {
            do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
            let work = Task.detached(priority: .userInitiated) { NoteMarkdownSyntax.spans(in: text) }
            let spans = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            apply(spans)
        }
    }
}
