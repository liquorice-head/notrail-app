import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A table remains one source block in the selectable document. TextKit keeps
/// its characters/selection offsets; the cells are drawn in a wrapped grid.
@MainActor enum NoteTextTableLayout {
    static let gutter: CGFloat = 32

    struct Row {
        let block: MarkdownBlock
        let isFirst: Bool
        let columnCount: Int
        let range: NSRange
        let cells: [NSAttributedString]
    }

    static func rows(in document: MacNoteDocument, map: (NSRange) -> NSRange) -> [Row] {
        var result: [Row] = []
        for part in document.parts where part.block.kind == .table {
            var start = part.content.location
            let rows = part.block.tableRows
            let columnCount = MarkdownTable(block: part.block)?.columnCount ?? 1
            for (index, row) in rows.enumerated() {
                let rendered = row.map { NoteInlineText.render($0, forEditing: true) }
                let cells = rendered.map { MacNoteDocument.native($0, kind: .paragraph) }
                let length = rendered.reduce(0) { $0 + max(1, String($1.characters).utf16.count) } + max(0, row.count - 1)
                result.append(Row(block: part.block, isFirst: index == 0, columnCount: columnCount,
                                  range: map(NSRange(location: start, length: length)), cells: cells))
                start += length + 1
            }
        }
        return result
    }

    static func columnWidth(columns: Int, width: CGFloat) -> CGFloat {
        max(94, (width - gutter) / CGFloat(max(1, columns)))
    }

    static func height(_ row: Row, width: CGFloat, interactive: Bool = false) -> CGFloat {
        let column = interactive ? columnWidth(columns: row.columnCount, width: width) : max(20, width / CGFloat(max(1, row.cells.count)))
        let padding: CGFloat = interactive ? 24 : 16
        let textHeight = row.cells.map {
            $0.boundingRect(with: CGSize(width: max(10, column - padding), height: .greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
        }.max() ?? 20
        return max(interactive ? 48 : 0, ceil(textHeight) + 16)
    }

    static func firstGlyph(of row: Row, layout: NSLayoutManager) -> Int? {
        guard row.range.length > 0, NSMaxRange(row.range) <= (layout.textStorage?.length ?? 0) else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: row.range, actualCharacterRange: nil)
        return glyphs.length > 0 ? glyphs.location : nil
    }

    static func configure(_ rows: [Row], storage: NSMutableAttributedString, width: CGFloat, interactive: Bool = false) {
        for row in rows where row.range.length > 0 && NSMaxRange(row.range) <= storage.length {
            let style = NSMutableParagraphStyle()
            let column = max(20, width / CGFloat(max(1, row.cells.count)))
            style.tabStops = (1..<max(1, row.cells.count)).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * column) }
            style.defaultTabInterval = column
            style.lineBreakMode = .byClipping
            style.minimumLineHeight = height(row, width: width, interactive: interactive) + (interactive && row.isFirst ? gutter : 0)
            style.maximumLineHeight = style.minimumLineHeight
            style.paragraphSpacing = 0
            storage.addAttribute(.paragraphStyle, value: style, range: row.range)
            // TextKit can discard per-glyph notShown flags when an inline image
            // changes size. Keep the selectable source text visually hidden even
            // after a later layout pass; the cells are drawn separately below.
            #if os(macOS)
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: row.range)
            #else
            storage.addAttribute(.foregroundColor, value: UIColor.clear, range: row.range)
            #endif
        }
    }

    static func hideNativeGlyphs(_ rows: [Row], layout: NSLayoutManager) {
        for row in rows where row.range.length > 0 && NSMaxRange(row.range) <= (layout.textStorage?.length ?? 0) {
            let glyphs = layout.glyphRange(forCharacterRange: row.range, actualCharacterRange: nil)
            for glyph in glyphs.location..<NSMaxRange(glyphs) { layout.setNotShownAttribute(true, forGlyphAt: glyph) }
        }
    }

    static func draw(_ rows: [Row], layout: NSLayoutManager, container: NSTextContainer, origin: CGPoint, width: CGFloat) {
        for row in rows where row.range.length > 0 {
            let glyphs = layout.glyphRange(forCharacterRange: row.range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let frame = CGRect(x: origin.x, y: origin.y + line.minY, width: width, height: height(row, width: width))
            let column = width / CGFloat(max(1, row.cells.count))
            #if os(macOS)
            NSColor.quaternaryLabelColor.setStroke()
            let grid = NSBezierPath(rect: frame); grid.lineWidth = 0.5; grid.stroke()
            #else
            UIColor.separator.setStroke()
            let grid = UIBezierPath(rect: frame); grid.lineWidth = 0.5; grid.stroke()
            #endif
            for (index, cell) in row.cells.enumerated() {
                let rect = CGRect(x: frame.minX + CGFloat(index) * column + 8, y: frame.minY + 8,
                                  width: max(8, column - 16), height: frame.height - 12)
                cell.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                if index > 0 {
                    #if os(macOS)
                    NSColor.quaternaryLabelColor.setStroke()
                    let path = NSBezierPath(); path.move(to: CGPoint(x: frame.minX + CGFloat(index) * column, y: frame.minY)); path.line(to: CGPoint(x: frame.minX + CGFloat(index) * column, y: frame.maxY)); path.lineWidth = 0.5; path.stroke()
                    #else
                    UIColor.separator.setStroke()
                    let path = UIBezierPath(); path.move(to: CGPoint(x: frame.minX + CGFloat(index) * column, y: frame.minY)); path.addLine(to: CGPoint(x: frame.minX + CGFloat(index) * column, y: frame.maxY)); path.lineWidth = 0.5; path.stroke()
                    #endif
                }
            }
        }
    }
}

/// Keeps the visual table in its TextKit reservation while prose remains a single selectable document.
@MainActor final class NoteTableHosts {
    #if os(macOS)
    typealias NativeView = NSView
    typealias NativeTextView = NSTextView
    #else
    typealias NativeView = UIView
    typealias NativeTextView = UITextView
    #endif

    @MainActor private final class Host {
        var block: MarkdownBlock
        var rowHeights: [CGFloat]
        var columnWidth: CGFloat
        var locale: Locale
        var accent: Color?
        let editing: NoteTableEditing
        let anchor: NoteTableAnchor
        #if os(macOS)
        let view: NSHostingView<AnyView>
        #else
        let controller: UIHostingController<AnyView>
        var view: UIView { controller.view }
        #endif

        init(block: MarkdownBlock, rowHeights: [CGFloat], columnWidth: CGFloat, editing: NoteTableEditing,
             anchor: NoteTableAnchor, content: AnyView, in textView: NativeTextView) {
            self.block = block
            self.rowHeights = rowHeights
            self.columnWidth = columnWidth
            self.locale = editing.locale
            self.accent = editing.accent
            self.editing = editing
            self.anchor = anchor
            #if os(macOS)
            view = NSHostingView(rootView: content)
            view.sizingOptions = []
            textView.addSubview(view)
            #else
            controller = UIHostingController(rootView: content)
            controller.safeAreaRegions = []
            view.backgroundColor = .clear
            let origin = textView.superview
            origin?.addSubview(view)
            attachController(near: textView)
            #endif
            anchor.view = view
        }

        #if os(iOS)
        func attachController(near textView: UITextView) {
            guard controller.parent == nil,
                  let parent = sequence(first: textView.next, next: { $0?.next })
                    .compactMap({ $0 as? UIViewController }).first else { return }
            parent.addChild(controller)
            controller.didMove(toParent: parent)
        }
        #endif

        func update(_ content: AnyView) {
            #if os(macOS)
            view.rootView = content
            #else
            controller.rootView = content
            #endif
        }

        func remove() {
            #if os(macOS)
            view.removeFromSuperview()
            #else
            controller.willMove(toParent: nil)
            view.removeFromSuperview()
            controller.removeFromParent()
            #endif
        }
    }

    private var hosts: [Int: Host] = [:]
    private var scheduledReveal: Int?
    var views: [NativeView] { hosts.keys.sorted().compactMap { hosts[$0]?.view } }

    func layout(_ rows: [NoteTextTableLayout.Row], editing: NoteTableEditing?, in textView: NativeTextView, width: CGFloat) {
        guard let editing else { removeAll(); return }
        #if os(macOS)
        guard let layout = textView.layoutManager else { return }
        let origin = textView.textContainerOrigin
        #else
        guard let surface = textView.superview else { return }
        let layout = textView.layoutManager
        let origin = CGPoint(x: textView.textContainerInset.left, y: textView.textContainerInset.top)
        #endif
        let grouped = Dictionary(grouping: rows, by: { $0.block.id })
        for id in hosts.keys.filter({ grouped[$0] == nil }) {
            hosts.removeValue(forKey: id)?.remove()
        }
        for (id, tableRows) in grouped {
            guard let first = tableRows.first, let glyph = NoteTextTableLayout.firstGlyph(of: first, layout: layout),
                  let table = MarkdownTable(block: first.block), tableRows.count == table.rowCount else {
                hosts.removeValue(forKey: id)?.remove()
                continue
            }
            let width = max(1, width)
            let columnWidth = NoteTextTableLayout.columnWidth(columns: table.columnCount, width: width)
            let heights = tableRows.map { NoteTextTableLayout.height($0, width: width, interactive: true) }
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let frameInText = CGRect(x: origin.x, y: origin.y + line.minY, width: width,
                                     height: heights.reduce(NoteTextTableLayout.gutter, +))
            let host: Host
            if let existing = hosts[id], existing.editing.session === editing.session, existing.editing.noteID == editing.noteID {
                if !existing.block.raw.utf8.elementsEqual(first.block.raw.utf8) || existing.columnWidth != columnWidth
                    || existing.rowHeights != heights || existing.locale != editing.locale || existing.accent != editing.accent {
                    existing.update(content(first.block, table: table, editing: editing,
                                            heights: heights, columnWidth: columnWidth, anchor: existing.anchor))
                    existing.block = first.block
                    existing.columnWidth = columnWidth
                    existing.rowHeights = heights
                    existing.locale = editing.locale
                    existing.accent = editing.accent
                }
                host = existing
            } else {
                hosts.removeValue(forKey: id)?.remove()
                let anchor = NoteTableAnchor()
                host = Host(block: first.block, rowHeights: heights, columnWidth: columnWidth, editing: editing, anchor: anchor,
                            content: content(first.block, table: table, editing: editing,
                                             heights: heights, columnWidth: columnWidth, anchor: anchor),
                            in: textView)
                hosts[id] = host
            }
            #if os(macOS)
            let frame = frameInText
            #else
            // Use a sibling view so UIKit's document-selection gestures never receive cell taps.
            host.attachController(near: textView)
            let frame = textView.convert(frameInText, to: surface)
            #endif
            if host.view.frame != frame { host.view.frame = frame }
            if editing.session.reveal == id { reveal(host.view, id: id, session: editing.session) }
        }
    }

    func removeAll() {
        hosts.values.forEach { $0.remove() }
        hosts.removeAll()
    }

    private func content(_ block: MarkdownBlock, table: MarkdownTable, editing: NoteTableEditing,
                         heights: [CGFloat], columnWidth: CGFloat, anchor: NoteTableAnchor) -> AnyView {
        AnyView(InlineNoteTable(part: block, table: table, editing: editing, rowHeights: heights,
                                columnWidth: columnWidth, tableAnchor: anchor)
            .id(block.id))
    }

    private func reveal(_ table: NativeView, id: Int, session: NoteTableSession) {
        guard scheduledReveal != id else { return }
        scheduledReveal = id
        DispatchQueue.main.async { [weak self, weak table] in
            self?.scheduledReveal = nil
            guard let table, session.reveal == id else { return }
            session.reveal = nil
            let target = CGRect(x: 0, y: 0, width: table.bounds.width,
                                height: min(136, table.bounds.height))
            #if os(macOS)
            table.scrollToVisible(target)
            #else
            let scroll = sequence(first: table.superview, next: { $0?.superview })
                .compactMap { $0 as? UIScrollView }.first { $0.isScrollEnabled }
            if let scroll {
                scroll.scrollRectToVisible(table.convert(target, to: scroll), animated: false)
            }
            #endif
        }
    }
}
