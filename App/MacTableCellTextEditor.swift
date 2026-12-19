#if os(macOS)
import AppKit
import SwiftUI

/// The cell keeps its native selection and marked text as the surrounding Markdown document redraws.
struct MacTableCellTextEditor: NSViewRepresentable {
    @Environment(\.noteInsertionColor) private var noteInsertionColor
    @Binding var text: AttributedString
    let history: NoteHistoryCommands?
    let isHeader: Bool
    let identifier: String

    final class TextView: NSTextView {
        let noteUndoManager = NoteMarkdownUndoManager()
        override var undoManager: UndoManager? { noteUndoManager }
        var didCommitComposition: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                window.makeFirstResponder(self)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if !hasMarkedText(), event.charactersIgnoringModifiers?.lowercased() == "z", noteUndoManager.history != nil {
                if modifiers == .command { noteUndoManager.undo(); return true }
                if modifiers == [.command, .shift] { noteUndoManager.redo(); return true }
            }
            return super.performKeyEquivalent(with: event)
        }

        override func resignFirstResponder() -> Bool {
            if hasMarkedText() { unmarkText() }
            return super.resignFirstResponder()
        }

        override func unmarkText() {
            super.unmarkText()
            didCommitComposition?()
        }

        override func insertText(_ string: Any, replacementRange: NSRange) {
            let wasMarked = hasMarkedText()
            super.insertText(string, replacementRange: replacementRange)
            if wasMarked { didCommitComposition?() }
        }
    }

    // Display fonts include a row's default weight. Preserve the note's semantic
    // attributes when native typing inherits that style, including for an empty cell.
    private final class RenderedStyle: NSObject, NSCopying {
        let source: AttributeContainer
        let presentation: NSDictionary
        static let key = NSAttributedString.Key("com.liquorice.notrail.table-rendered-style")

        init(_ source: AttributeContainer, _ native: [NSAttributedString.Key: Any]) {
            self.source = source
            self.presentation = Self.presentation(native)
        }

        func copy(with zone: NSZone? = nil) -> Any { self }

        static func presentation(_ native: [NSAttributedString.Key: Any]) -> NSDictionary {
            let keys: [NSAttributedString.Key] = [.font, .foregroundColor, .backgroundColor, .link, .underlineStyle, .strikethroughStyle]
            var styles = native.filter { keys.contains($0.key) }
            // TextKit supplies its default paragraph style on the first keystroke.
            // A note cell only serializes explicitly applied paragraph alignment.
            if let paragraph = native[.paragraphStyle] as? NSParagraphStyle, paragraph.alignment != .natural {
                styles[.paragraphStyle] = paragraph.alignment.rawValue
            }
            return NSDictionary(dictionary: styles)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: MacTableCellTextEditor
        var displayed: AttributedString?
        var applying = false

        init(_ owner: MacTableCellTextEditor) { self.owner = owner }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? TextView { commit(view) }
        }

        func commit(_ view: TextView) {
            guard !applying, !view.hasMarkedText() else { return }
            if let displayed, displayed != owner.text {
                owner.refresh(view, coordinator: self)
                return
            }
            let storage = view.attributedString()
            var value = AttributedString()
            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
                if let style = attrs[RenderedStyle.key] as? RenderedStyle,
                   style.presentation == RenderedStyle.presentation(attrs) {
                    value.append(AttributedString((storage.string as NSString).substring(with: range), attributes: style.source))
                } else if let rich = MacNoteDocument.richText(storage.attributedSubstring(from: range)) {
                    value.append(rich)
                }
            }
            guard value != displayed else { return }
            displayed = value
            owner.text = value
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TextView {
        let view = TextView()
        view.isRichText = true
        view.importsGraphics = false
        view.drawsBackground = false
        view.allowsUndo = false
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NSSize(width: 0, height: 3)
        view.setAccessibilityIdentifier(identifier)
        view.noteUndoManager.history = history
        view.delegate = context.coordinator
        view.didCommitComposition = { [weak view, weak coordinator = context.coordinator] in
            if let view { coordinator?.commit(view) }
        }
        refresh(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: TextView, context: Context) {
        view.insertionPointColor = noteInsertionColor.map(NSColor.init) ?? .textColor
        context.coordinator.owner = self
        view.noteUndoManager.history = history
        refresh(view, coordinator: context.coordinator)
    }

    private func rendered(_ value: AttributedString) -> NSMutableAttributedString {
        let native = NSMutableAttributedString(attributedString: MacNoteDocument.native(value, kind: .paragraph))
        for run in value.runs {
            let range = NSRange(run.range, in: value)
            var attrs = native.attributes(at: range.location, effectiveRange: nil)
            if isHeader, NoteInlineText.pointSize(in: run.attributes) == nil,
               NoteInlineText.fontFamily(in: run.attributes) == nil, let font = attrs[.font] as? NSFont,
               font.fontDescriptor.symbolicTraits.intersection([.bold, .italic, .monoSpace]).isEmpty {
                attrs[.font] = NSFont.systemFont(ofSize: font.pointSize, weight: .medium)
            }
            attrs[RenderedStyle.key] = RenderedStyle(run.attributes, attrs)
            native.setAttributes(attrs, range: range)
        }
        return native
    }

    private func refresh(_ view: TextView, coordinator: Coordinator) {
        let value = text
        guard coordinator.displayed != value, !view.hasMarkedText() else { return }
        let selected = view.selectedRange()
        let native = rendered(value)
        coordinator.applying = true
        defer { coordinator.applying = false }
        coordinator.displayed = value
        view.textStorage?.setAttributedString(native)
        let start = min(selected.location, native.length)
        view.setSelectedRange(NSRange(location: start, length: min(selected.length, native.length - start)))
        if native.length == 0 {
            view.typingAttributes = rendered(AttributedString(" ")).attributes(at: 0, effectiveRange: nil)
        }
    }
}
#endif
