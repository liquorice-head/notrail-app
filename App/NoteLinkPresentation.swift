import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A source-preserving native document projection. Folding is available during
/// editing; URL shortening and its disclosure slots are reading-only.
@MainActor struct NoteLinkPresentation {
    struct Replacement {
        let source: NSRange
        let display: NSRange
        let prefersFollowingText: Bool
    }
    struct Anchor {
        struct Key: Hashable {
            let source: NSRange
            let url: URL
        }

        let key: Key
        let slot: NSRange
        let paragraph: NSRange
    }
    struct HeadingAnchor {
        let row: Int
        let range: NSRange
        let collapsed: Bool
        let title: String
        let key: String
    }
    struct CodeAnchor {
        let row: Int
        let range: NSRange
        let text: String
    }
    struct Section {
        let row: Int
        let key: String
        /// Native source content after the heading, up to the next peer heading.
        let range: NSRange
        let collapsed: Bool
    }

    let attributed: NSAttributedString
    let anchors: [Anchor]
    let replacements: [Replacement]
    let headingAnchors: [HeadingAnchor]
    let codeAnchors: [CodeAnchor]
    let quoteAnchors: [NoteQuoteLayout.Anchor]
    let bodyTitleRange: NSRange?
    let hiddenRanges: [NSRange]
    let sections: [Section]
    private let sourceLength: Int

    init(_ document: MacNoteDocument, collapsedHeadings: Set<Int> = [], compactLinks: Bool = true,
         bodyTitleGap: CGFloat = 0, hideCompletedChecklistItems: Bool = false) {
        let original = NSMutableAttributedString(attributedString: document.attributed)
        let partsByRow = Dictionary(uniqueKeysWithValues: document.parts.map { ($0.block.id, $0) })
        let nativeSections: [(MacNoteDocument.Part, NoteHeadingSection, NSRange)] =
            NoteHeadingFolding.sections(in: document.source, excludingBodyTitle: document.excludesBodyTitle).compactMap { section in
                guard let heading = partsByRow[section.heading.id],
                      heading.content.length > 0 else { return nil }
                let boundary = partsByRow[section.contentLines.upperBound]
                let start = NSMaxRange(heading.range)
                let end = boundary.map { max(start, $0.range.location - 1) } ?? original.length
                guard end > start else { return nil }
                return (heading, section, NSRange(location: start, length: end - start))
            }
        let sections = nativeSections.map { heading, section, range in
            Section(row: heading.block.id, key: section.key, range: range,
                    collapsed: collapsedHeadings.contains(heading.block.id))
        }
        var hiddenRanges = sections.filter(\.collapsed).map(\.range)
        var followingChecklistBoundaries: Set<Int> = []
        if hideCompletedChecklistItems {
            let titleRow = document.excludesBodyTitle ? document.bodyTitlePart?.block.id : nil
            func isCompleted(_ index: Int) -> Bool {
                let block = document.parts[index].block
                return block.id != titleRow && block.kind == .checklist(true)
            }
            var index = 0
            while index < document.parts.count {
                guard isCompleted(index) else { index += 1; continue }
                let first = index
                repeat { index += 1 } while index < document.parts.count && isCompleted(index)
                var start = document.parts[first].range.location
                let end: Int
                if index < document.parts.count {
                    end = document.parts[index].range.location
                    followingChecklistBoundaries.insert(start)
                } else {
                    start = max(0, start - 1)
                    end = original.length
                }
                hiddenRanges.append(NSRange(location: start, length: end - start))
            }
        }
        var hidden: [NSRange] = []
        for range in hiddenRanges.sorted(by: { $0.location < $1.location }) {
            if let last = hidden.last, NSMaxRange(last) >= range.location {
                hidden[hidden.count - 1] = NSUnionRange(last, range)
            } else {
                hidden.append(range)
            }
        }
        func visible(_ range: NSRange) -> Bool {
            // An empty final block still belongs to its folded section. Caret
            // boundary mapping below deliberately uses different semantics.
            if range.length == 0 {
                return !hidden.contains { range.location > $0.location && range.location <= NSMaxRange($0) }
            }
            return !hidden.contains { Self.intersects(range, hidden: $0) }
        }
        // Reserve space inside the same native paragraph, rather than adding a
        // separate row or changing the note's source indentation.
        for (heading, _, _) in nativeSections where visible(heading.range) {
            let style = (original.attribute(.paragraphStyle, at: heading.range.location, effectiveRange: nil)
                as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent += 22
            style.headIndent += 22
            original.addAttribute(.paragraphStyle, value: style, range: heading.range)
        }
        var links: [(NSRange, URL)] = []
        if compactLinks {
            for part in document.parts where part.block.kind != .code && part.content.length > 0 {
                let label = (original.string as NSString).substring(with: part.content)
                if let url = NoteInlineText.standaloneAddress(label) {
                    original.addAttribute(.link, value: url, range: part.content)
                }
            }
            original.enumerateAttribute(.link, in: NSRange(location: 0, length: original.length)) { value, range, _ in
                guard let url = value as? URL, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      url.user == nil, url.password == nil, visible(range) else { return }
                links.append((range, url))
            }
        }
        let output = NSMutableAttributedString(string: "")
        var cursor = 0
        var slots: [(Anchor.Key, NSRange)] = []
        var replacements: [Replacement] = []
        let codeLineSlots = document.parts.filter {
            $0.block.kind == .code && ($0.block.text.isEmpty || $0.block.text.hasSuffix("\n")) && visible($0.range)
        }
        let events: [(NSRange, URL?, Bool)] = (links.map { ($0.0, Optional($0.1), false) }
            + hidden.map { ($0, Optional<URL>.none, false) }
            + codeLineSlots.map { (NSRange(location: NSMaxRange($0.content), length: 0), Optional<URL>.none, true) }).sorted { $0.0.location < $1.0.location }
        for (range, eventURL, codePlaceholder) in events {
            output.append(original.attributedSubstring(from: NSRange(location: cursor, length: range.location - cursor)))
            let start = output.length
            if codePlaceholder {
                // Reserve one native line without inserting a character in the
                // source document, selection payload or saved Markdown.
                output.append(NSAttributedString(string: "\u{200B}", attributes: [
                    .font: NoteNativeFont.monospacedSystemFont(ofSize: NoteNativeFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular),
                    .foregroundColor: NoteNativeColor.clear]))
            } else if let url = eventURL {
                let label = (original.string as NSString).substring(with: range)
                if NoteInlineText.standaloneAddress(label) != nil {
                    output.append(NSAttributedString(string: NoteLinkAddress.compact(url),
                        attributes: original.attributes(at: range.location, effectiveRange: nil)))
                } else {
                    output.append(original.attributedSubstring(from: range))
                }
                let slot = NSRange(location: output.length, length: 2)
                var attributes = original.attributes(at: range.location, effectiveRange: nil)
                attributes.removeValue(forKey: .link)
                attributes[.font] = NoteNativeFont.monospacedSystemFont(ofSize: 18, weight: .regular)
                output.append(NSAttributedString(string: "\u{00a0}\u{00a0}", attributes: attributes))
                slots.append((Anchor.Key(source: range, url: url), slot))
            }
            replacements.append(Replacement(source: range,
                display: NSRange(location: start, length: output.length - start),
                prefersFollowingText: followingChecklistBoundaries.contains(range.location) && output.length == start))
            cursor = NSMaxRange(range)
        }
        output.append(original.attributedSubstring(from: NSRange(location: cursor, length: original.length - cursor)))
        let codeAnchors = document.parts.compactMap { part -> CodeAnchor? in
            guard part.block.kind == .code, visible(part.range) else { return nil }
            var range = Self.map(part.content, replacements: replacements, toSource: false)
            if part.block.text.isEmpty || part.block.text.hasSuffix("\n") { range.length += 1 }
            return CodeAnchor(row: part.block.id, range: range, text: part.block.text)
        }
        NoteCodeBlockLayout.configure(codeAnchors.map(\.range), in: output)
        self.codeAnchors = codeAnchors
        let bodyTitle = document.bodyTitlePart
        let metadataAfterRow = bodyTitleGap > 0 ? bodyTitle?.block.id : nil
        var quotes: [NoteQuoteLayout.Anchor] = []
        var previousQuote: MarkdownBlock?
        for part in document.parts where part.block.kind == .quote && visible(part.range) {
            let range = Self.map(part.range, replacements: replacements, toSource: false)
            let prefixLength = part.content.location - part.range.location
            let anchor = NoteQuoteLayout.configure(range, prefixLength: prefixLength, in: output)
            if let previousQuote, NoteQuoteLayout.continues(part.block, after: previousQuote, metadataAfter: metadataAfterRow),
               let last = quotes.last {
                quotes[quotes.count - 1].range = NSUnionRange(last.range, range)
            } else {
                quotes.append(anchor)
            }
            previousQuote = part.block
        }
        quoteAnchors = quotes
        let titleRange = bodyTitle.flatMap { part -> NSRange? in
            guard visible(part.range) else { return nil }
            if part.block.kind == .code { return codeAnchors.first { $0.row == part.block.id }?.range }
            return Self.map(part.content, replacements: replacements, toSource: false)
        }
        bodyTitleRange = titleRange
        // Apply the metadata reservation after block styling. A code block may
        // itself be the imported body title, including its final empty line.
        if bodyTitleGap > 0, let titleRange, titleRange.length > 0 {
            let paragraph = (output.string as NSString).paragraphRange(for:
                NSRange(location: NSMaxRange(titleRange) - 1, length: 1))
            let range = NSIntersectionRange(titleRange, paragraph)
            let style = (output.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.paragraphSpacing += bodyTitleGap
            output.addAttribute(.paragraphStyle, value: style, range: range)
        }
        attributed = output
        let displayed = output.string as NSString
        anchors = slots.map { key, slot in
            Anchor(key: key, slot: slot, paragraph: displayed.paragraphRange(for: slot))
        }
        self.replacements = replacements
        self.sections = sections
        self.hiddenRanges = hidden
        sourceLength = original.length
        headingAnchors = nativeSections.compactMap { heading, section, _ in
            guard visible(heading.range) else { return nil }
            return HeadingAnchor(row: heading.block.id,
                range: Self.map(heading.content, replacements: replacements, toSource: false),
                collapsed: collapsedHeadings.contains(heading.block.id),
                title: String(heading.text.characters), key: section.key)
        }
    }

    func sourceRange(_ range: NSRange) -> NSRange {
        let clamped = Self.clamped(range, length: attributed.length)
        // Select All includes a final folded section even though its content has
        // no displayed characters after the last visible heading.
        if clamped.location == 0 && clamped.length > 0 && clamped.length == attributed.length {
            return NSRange(location: 0, length: sourceLength)
        }
        return Self.map(clamped, replacements: replacements, toSource: true)
    }
    func displayRange(_ range: NSRange) -> NSRange {
        Self.map(Self.clamped(range, length: sourceLength), replacements: replacements, toSource: false)
    }
    func isVisible(_ range: NSRange) -> Bool { !intersectsHidden(range) }
    func intersectsHidden(_ sourceRange: NSRange) -> Bool {
        hiddenRanges.contains { Self.intersects(sourceRange, hidden: $0) }
    }
    /// Reveals all collapsed ancestors containing a requested source selection,
    /// while preserving unrelated sections and a nested child's own fold state.
    func revealingRows(for sourceRange: NSRange) -> Set<Int> {
        Set(sections.filter { section in
            guard section.collapsed else { return false }
            if sourceRange.length == 0 {
                return sourceRange.location > section.range.location && sourceRange.location <= NSMaxRange(section.range)
            }
            return Self.intersects(sourceRange, hidden: section.range)
        }.map(\.row))
    }

    private static func intersects(_ range: NSRange, hidden: NSRange) -> Bool {
        guard range.location != NSNotFound else { return false }
        if range.length == 0 {
            // The fold boundary belongs to the end of its visible heading.
            return range.location > hidden.location && range.location < NSMaxRange(hidden)
        }
        return NSIntersectionRange(range, hidden).length > 0
    }
    private static func clamped(_ range: NSRange, length: Int) -> NSRange {
        guard range.location != NSNotFound else { return NSRange(location: NSNotFound, length: 0) }
        let start = max(0, min(length, range.location))
        return NSRange(location: start, length: max(0, min(range.length, length - start)))
    }
    private static func map(_ range: NSRange, replacements: [Replacement], toSource: Bool) -> NSRange {
        guard range.location != NSNotFound else { return range }
        func offset(_ position: Int) -> Int {
            var delta = 0
            for replacement in replacements {
                let from = toSource ? replacement.display : replacement.source
                let to = toSource ? replacement.source : replacement.display
                if position < from.location { break }
                // A collapsed range has no glyphs. At the boundary retain the
                // visible heading's end; only positions after it skip content.
                if from.length == 0 && position == from.location {
                    return replacement.prefersFollowingText ? NSMaxRange(to) : to.location
                }
                if position < NSMaxRange(from) {
                    return to.location + min(position - from.location, to.length)
                }
                delta += to.length - from.length
            }
            return position + delta
        }
        let start = offset(range.location)
        return NSRange(location: start, length: max(0, offset(NSMaxRange(range)) - start))
    }
}

@MainActor enum NoteQuoteLayout {
    struct Anchor {
        var range: NSRange
        let indent: CGFloat
    }

    static let textInset: CGFloat = 18
    static let stripeWidth: CGFloat = 2
    static let stripeOffset: CGFloat = 1

    static func continues(_ block: MarkdownBlock, after previous: MarkdownBlock, metadataAfter: Int?) -> Bool {
        block.kind == .quote && previous.kind == .quote && previous.id != metadataAfter
            && previous.lines.upperBound == block.lines.lowerBound
            && MacNoteDocument.paragraphIndent(for: previous) == MacNoteDocument.paragraphIndent(for: block)
    }

    static func configure(_ range: NSRange, prefixLength: Int, in text: NSMutableAttributedString) -> Anchor {
        let prefix = NSRange(location: range.location, length: prefixLength)
        let style = (text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
            as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        let indent = style.firstLineHeadIndent
        // Keep the structural prefix and its selection offsets while drawing the visible stripe separately.
        let font = text.attribute(.font, at: prefix.location, effectiveRange: nil) as? NoteNativeFont
            ?? .systemFont(ofSize: 17)
        let marker = (text.string as NSString).substring(with: prefix) as NSString
        let markerWidth = marker.size(withAttributes: [.font: font]).width
        let inset = max(textInset, markerWidth)
        style.firstLineHeadIndent = indent + inset - markerWidth
        style.headIndent = indent + inset
        text.addAttribute(.paragraphStyle, value: style, range: range)
        text.addAttribute(.foregroundColor, value: NoteNativeColor.clear, range: prefix)
        return Anchor(range: range, indent: indent)
    }

    static func stripe(for anchor: Anchor, layout: NSLayoutManager, container: NSTextContainer, origin: CGPoint) -> CGRect? {
        guard NSMaxRange(anchor.range) <= (layout.textStorage?.length ?? 0) else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: anchor.range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let first = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let last = layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
        return CGRect(x: origin.x + container.lineFragmentPadding + anchor.indent + stripeOffset,
                      y: origin.y + first.minY + 1, width: stripeWidth, height: max(1, last.maxY - first.minY - 2))
    }

    static func draw(_ anchors: [Anchor], layout: NSLayoutManager, container: NSTextContainer, origin: CGPoint, dirty: CGRect) {
        guard !anchors.isEmpty else { return }
        MacNoteDocument.secondaryTextColor.setFill()
        for anchor in anchors {
            guard let stripe = stripe(for: anchor, layout: layout, container: container, origin: origin),
                  stripe.intersects(dirty) else { continue }
            #if os(macOS)
            NSBezierPath(rect: stripe).fill()
            #else
            UIBezierPath(rect: stripe).fill()
            #endif
        }
    }
}


extension NSMutableAttributedString {
    /// The display string is replaced when the theme changes. The source document and explicit ink stay intact.
    @MainActor
    func applySemanticColors(_ palette: AppSurfacePalette) {
        guard palette.hasSemanticColors, length > 0 else { return }
        let text = palette.color(for: .text).map(NoteNativeColor.init)
        let secondary = palette.color(for: .secondaryText).map(NoteNativeColor.init)
        let link = palette.color(for: .link).map(NoteNativeColor.init)
        enumerateAttributes(in: NSRange(location: 0, length: length)) { attributes, range, _ in
            guard let original = attributes[.foregroundColor] as? NoteNativeColor else { return }
            let ink = if attributes[.link] != nil,
                         original == MacNoteDocument.linkColor || original == MacNoteDocument.textColor {
                link
            } else if original == MacNoteDocument.textColor {
                text
            } else if original == MacNoteDocument.secondaryTextColor {
                secondary
            } else {
                nil as NoteNativeColor?
            }
            if let ink { addAttribute(.foregroundColor, value: ink, range: range) }
        }
    }
}
