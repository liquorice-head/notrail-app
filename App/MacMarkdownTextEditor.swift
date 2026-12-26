#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Plain Markdown source with layout-only room for imported-title metadata.
/// Every source character remains in one native responder and one history.
struct MacMarkdownTextEditor: NSViewRepresentable {
    @Environment(\.noteInsertionColor) private var noteInsertionColor
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    @Binding var focused: Bool
    private let source: NoteMarkdownSource?
    let history: NoteHistoryCommands?
    let onBoundary: () -> Void
    private var onPasteAttachments: (() -> Bool)?
    private var prepareClipboardPaste: ((String, Data?) -> String)?
    private var bodyTitleGap: CGFloat = 0
    private var bodyTitleLines: Range<Int>?
    private var onBodyTitleBottom: ((CGFloat?) -> Void)?
    private var selectionRequest: MacNoteEditorRequest?
    private var onSelection: ((NSRange) -> Void)?
    private var normalizeChecklistEdit: ((String, NSRange) -> (String, NSRange))?
    private var matchesDisplay: ((String) -> Bool)?
    private var onTransaction: NoteMarkdownInput.Transaction?

    init(text: Binding<String>, focused: Binding<Bool>, history: NoteHistoryCommands?,
         onBoundary: @escaping () -> Void, source: NoteMarkdownSource? = nil) {
        _text = text
        _focused = focused
        self.source = source
        self.history = history
        self.onBoundary = onBoundary
    }

    func attachmentPaste(enabled: Bool, perform: @escaping () -> Bool,
                         prepare: ((String, Data?) -> String)? = nil) -> Self {
        var editor = self
        editor.onPasteAttachments = enabled ? perform : nil
        editor.prepareClipboardPaste = prepare
        return editor
    }

    func transactions(selection: MacNoteEditorRequest?, onSelection: @escaping (NSRange) -> Void = { _ in },
                      normalize: ((String, NSRange) -> (String, NSRange))? = nil,
                      matchesDisplay: ((String) -> Bool)? = nil,
                      perform: @escaping NoteMarkdownInput.Transaction) -> Self {
        var editor = self
        editor.selectionRequest = selection
        editor.onSelection = onSelection
        editor.normalizeChecklistEdit = normalize
        editor.matchesDisplay = matchesDisplay
        editor.onTransaction = perform
        return editor
    }

    func bodyTitleMetadata(gap: CGFloat, titleLines: Range<Int>?, onTitleBottom: @escaping (CGFloat?) -> Void) -> Self {
        var editor = self
        editor.bodyTitleGap = max(0, gap)
        editor.bodyTitleLines = titleLines
        editor.onBodyTitleBottom = onTitleBottom
        return editor
    }

    final class TextView: NSTextView {
        let noteUndoManager = NoteMarkdownUndoManager()
        override var undoManager: UndoManager? { noteUndoManager }
        var beforeNativeEdit: ((NSRange) -> Void)?
        var afterNativeEdit: (() -> Void)?
        private var nativeEditDepth = 0
        private var isPasting = false
        private(set) var typedMarkdownCharacter: String?
        var darkSyntax = false
        private let syntaxColoring = NoteMarkdownSyntaxColoring()
        private(set) var settingMarkedText = false

        private func performNativeEdit(capturesSelection: Bool = true, _ action: () -> Void) {
            if nativeEditDepth == 0, capturesSelection { beforeNativeEdit?(selectedRange()) }
            nativeEditDepth += 1
            defer {
                nativeEditDepth -= 1
                if nativeEditDepth == 0, !settingMarkedText, !hasMarkedText() { afterNativeEdit?() }
            }
            action()
        }
        override func insertText(_ insertString: Any, replacementRange: NSRange) {
            let previous = typedMarkdownCharacter
            if nativeEditDepth == 0, !isPasting, !settingMarkedText, !hasMarkedText(),
               let character = insertString as? String, character.utf16.count == 1,
               replacementRange.location == NSNotFound || replacementRange == selectedRange() {
                typedMarkdownCharacter = character
            }
            defer { typedMarkdownCharacter = previous }
            performNativeEdit { super.insertText(insertString, replacementRange: replacementRange) }
        }
        override func deleteBackward(_ sender: Any?) {
            performNativeEdit { super.deleteBackward(sender) }
        }
        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            performNativeEdit {
                let wasSettingMarkedText = settingMarkedText
                settingMarkedText = true
                defer { settingMarkedText = wasSettingMarkedText }
                super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            }
        }
        override func unmarkText() {
            performNativeEdit(capturesSelection: false) { super.unmarkText() }
        }
        var focusChanged: ((Bool) -> Void)?
        var pasteAttachments: (() -> Bool)?
        var prepareClipboardPaste: ((String, Data?) -> String)?
        var bodyTitleGap: CGFloat = 0
        var bodyTitleLines: Range<Int>?
        var onBodyTitleBottom: ((CGFloat?) -> Void)?
        private static let gapAttribute = NSAttributedString.Key("NotrailSourceTitleGap")
        private var titleRange: NSRange?
        private var metadataSignature: String?
        private var appliedGap: CGFloat = -1
        private var appliedLines: Range<Int>?
        private var reportedTitleBottom: CGFloat?

        override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
            super.drawInsertionPoint(in: MacNoteTextEditor.TextView.textCaretRect(rect, in: self, at: selectedRange().location), color: color, turnedOn: flag)
        }

        override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
            MacNoteTextEditor.TextView.screenCaretRect(super.firstRect(forCharacterRange: range, actualRange: actualRange), in: self, range: range)
        }

        override func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            if result { focusChanged?(true) }
            return result
        }

        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            if result { focusChanged?(false) }
            return result
        }

        override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            if menuItem.action == #selector(paste(_:)), isEditable, pasteAttachments != nil,
               NSPasteboard.general.types?.contains(where: {
                   $0 == .fileURL || UTType($0.rawValue)?.conforms(to: .image) == true
               }) == true { return true }
            return super.validateMenuItem(menuItem)
        }

        override func paste(_ sender: Any?) {
            isPasting = true
            defer { isPasting = false }
            let board = NSPasteboard.general
            if let markdown = board.string(forType: MacNoteTextEditor.TextView.markdownType) {
                let metadata = board.data(forType: .init(NoteClipboard.attachmentType))
                insertText(prepareClipboardPaste?(markdown, metadata) ?? markdown, replacementRange: selectedRange())
                return
            }
            if pasteAttachments?() == true { return }
            super.paste(sender)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if event.charactersIgnoringModifiers?.lowercased() == "z", noteUndoManager.history != nil {
                if modifiers == .command { noteUndoManager.undo(); return true }
                if modifiers == [.command, .shift] { noteUndoManager.redo(); return true }
            }
            return super.performKeyEquivalent(with: event)
        }

        func invalidateSyntaxColors() { syntaxColoring.invalidate() }

        func updateSyntaxColors() {
            let dark = darkSyntax
            syntaxColoring.update(string, dark: dark) { [weak self] spans in
                guard let self, !settingMarkedText, !hasMarkedText(),
                      let layoutManager, let textStorage, textStorage.length > 0 else { return }
                layoutManager.removeTemporaryAttribute(.foregroundColor,
                                                       forCharacterRange: NSRange(location: 0, length: textStorage.length))
                for span in spans {
                    layoutManager.addTemporaryAttribute(.foregroundColor, value: NSColor(span.tone.color(dark: dark)),
                                                        forCharacterRange: span.range)
                }
            }
        }

        func updateMetadataLayout() {
            guard let storage = textStorage else { return }
            let source = string
            // Cancelling marked text restores the previous string but AppKit
            // replaces its attributes. Check the actual reservation as well.
            let hasGap = titleRange.map { range in
                let end = NSMaxRange(range)
                guard end > 0, end <= storage.length else { return false }
                let style = storage.attribute(.paragraphStyle, at: end - 1, effectiveRange: nil) as? NSParagraphStyle
                return style?.paragraphSpacing == bodyTitleGap
            } ?? true
            guard !hasGap || metadataSignature?.utf8.elementsEqual(source.utf8) != true
                    || appliedGap != bodyTitleGap || appliedLines != bodyTitleLines else {
                reportTitleBottom()
                return
            }
            metadataSignature = source
            appliedGap = bodyTitleGap
            appliedLines = bodyTitleLines
            var oldRanges: [NSRange] = []
            storage.enumerateAttribute(Self.gapAttribute, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if value != nil { oldRanges.append(range) }
            }
            storage.beginEditing()
            for range in oldRanges {
                storage.removeAttribute(Self.gapAttribute, range: range)
                storage.removeAttribute(.paragraphStyle, range: range)
            }
            titleRange = nil
            if bodyTitleGap > 0, let lines = bodyTitleLines,
               let ranges = Self.sourceTitleRanges(source, lines: lines) {
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = bodyTitleGap
                storage.addAttributes([.paragraphStyle: style, Self.gapAttribute: true], range: ranges.lastLine)
                titleRange = ranges.title
            }
            storage.endEditing()
            needsLayout = true
            reportTitleBottom()
        }

        private static func sourceTitleRanges(_ source: String, lines: Range<Int>) -> (title: NSRange, lastLine: NSRange)? {
            let values = source.components(separatedBy: "\n")
            guard !lines.isEmpty, lines.lowerBound >= 0, lines.upperBound <= values.count else { return nil }
            let start = values.prefix(lines.lowerBound).reduce(0) { $0 + $1.utf16.count + 1 }
            let lastStart = start + values[lines].dropLast().reduce(0) { $0 + $1.utf16.count + 1 }
            let lastLength = values[lines.upperBound - 1].utf16.count
            guard lastLength > 0 else { return nil }
            return (NSRange(location: start, length: lastStart + lastLength - start),
                    NSRange(location: lastStart, length: lastLength))
        }

        override func layout() {
            super.layout()
            reportTitleBottom()
        }

        func reportTitleBottom() {
            let bottom: CGFloat?
            if let range = titleRange, NSMaxRange(range) <= string.utf16.count,
               let layoutManager, let textContainer {
                layoutManager.ensureLayout(for: textContainer)
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                bottom = rect.maxY + textContainerOrigin.y
            } else { bottom = nil }
            guard bottom != reportedTitleBottom else { return }
            reportedTitleBottom = bottom
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedTitleBottom == bottom else { return }
                self.onBodyTitleBottom?(bottom)
            }
        }
    }

    func makeNSView(context: Context) -> TextView {
        let view = TextView()
        source?.read = { [weak view] in view?.string }
        view.darkSyntax = colorScheme == .dark
        view.delegate = context.coordinator
        view.beforeNativeEdit = { [weak coordinator = context.coordinator] range in
            guard let coordinator, !coordinator.applyingExternalText else { return }
            coordinator.pendingSelection = range
        }
        view.afterNativeEdit = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.finishComposition(in: view)
        }
        view.noteUndoManager.hasComposition = { [weak coordinator = context.coordinator] in
            coordinator?.input.isComposing == true
        }
        view.noteUndoManager.cancelComposition = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return false }
            return coordinator?.cancelComposition(in: view) == true
        }
        view.pasteAttachments = onPasteAttachments
        view.prepareClipboardPaste = prepareClipboardPaste
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = false
        view.drawsBackground = false
        view.isEditable = true
        view.isSelectable = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 0, height: 8)
        view.textContainer?.widthTracksTextView = true
        view.font = NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        view.textColor = .labelColor
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.setAccessibilityLabel(AppLocalization.locale.localized("Note Markdown"))
        view.setAccessibilityIdentifier("markdown-source-editor")
        view.string = text
        view.focusChanged = { [weak coordinator = context.coordinator] focused in
            guard let coordinator, coordinator.parent.focused != focused else { return }
            coordinator.parent.onBoundary()
            coordinator.parent.focused = focused
        }
        return view
    }

    func updateNSView(_ view: TextView, context: Context) {
        view.insertionPointColor = noteInsertionColor.map(NSColor.init) ?? .textColor
        context.coordinator.parent = self
        view.darkSyntax = colorScheme == .dark
        view.pasteAttachments = onPasteAttachments
        view.prepareClipboardPaste = prepareClipboardPaste
        view.noteUndoManager.history = history
        view.bodyTitleGap = bodyTitleGap
        view.bodyTitleLines = bodyTitleLines
        view.onBodyTitleBottom = onBodyTitleBottom
        let text = self.text
        let composingCurrentSource = context.coordinator.input.isComposing
            && (matchesDisplay?(context.coordinator.input.source)
                ?? context.coordinator.input.source.utf8.elementsEqual(text.utf8))
        if !view.string.utf8.elementsEqual(text.utf8), !composingCurrentSource {
            let selection = NoteMarkdownInput.selection(view.selectedRange(), adjustedFrom: view.string, to: text)
            context.coordinator.applyingExternalText = true
            context.coordinator.pendingSelection = nil
            context.coordinator.pendingEdit = nil
            view.invalidateSyntaxColors()
            context.coordinator.input = NoteMarkdownInput(source: text)
            view.unmarkText()
            view.string = text
            let length = text.utf16.count
            let start = min(selection.location, length)
            view.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
            context.coordinator.lastSelection = view.selectedRange()
            context.coordinator.applyingExternalText = false
        }
        if !composingCurrentSource {
            view.updateSyntaxColors()
            view.updateMetadataLayout()
        }
        if let request = selectionRequest, request.id != context.coordinator.selectionRequestID {
            context.coordinator.selectionRequestID = request.id
            let start = min(max(0, request.range.location), view.string.utf16.count)
            view.setSelectedRange(NSRange(location: start, length: min(request.range.length, view.string.utf16.count - start)))
            context.coordinator.lastSelection = view.selectedRange()
            view.scrollRangeToVisible(view.selectedRange())
            if request.destinationHighlight {
                DispatchQueue.main.async { [weak view, coordinator = context.coordinator] in
                    guard let view, coordinator.selectionRequestID == request.id,
                          view.selectedRange().location == request.range.location,
                          let range = request.destinationLine(in: view.string as NSString),
                          let layout = view.layoutManager, let container = view.textContainer else { return }
                    view.wantsLayer = true
                    guard let layer = view.layer else { return }
                    let rects = NativeNoteMotion.noteRangeRects(range, layout: layout,
                                                               container: container, origin: view.textContainerOrigin)
                    NativeNoteMotion.highlight(rects, in: layer, color: NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor)
                }
            }
        }
        if focused != (view.window?.firstResponder === view) {
            DispatchQueue.main.async { [weak view, coordinator = context.coordinator] in
                guard let view, let window = view.window else { return }
                if coordinator.parent.focused {
                    window.makeFirstResponder(view)
                } else if window.firstResponder === view {
                    window.makeFirstResponder(nil)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let container = view.textContainer, let layout = view.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let bottom = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: max(36, ceil(bottom + 2 * view.textContainerInset.height)))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacMarkdownTextEditor
        var applyingExternalText = false
        var selectionRequestID: UUID?
        var pendingSelection: NSRange?
        var pendingEdit: NoteMarkdownCompletion.Replacement?
        var lastSelection: NSRange?
        var input: NoteMarkdownInput
        init(_ parent: MacMarkdownTextEditor) {
            self.parent = parent
            input = NoteMarkdownInput(source: parent.text)
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            if !applyingExternalText {
                if pendingSelection == nil { pendingSelection = textView.selectedRange() }
                pendingEdit = replacementString.map { .init(range: affectedCharRange, text: $0) }
            }
            return true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !applyingExternalText, pendingSelection == nil, let view = notification.object as? TextView else { return }
            lastSelection = view.selectedRange()
            let range = view.selectedRange()
            DispatchQueue.main.async { [weak self] in self?.parent.onSelection?(range) }
        }

        func textDidChange(_ notification: Notification) {
            guard !applyingExternalText, let view = notification.object as? TextView else { return }
            let before = pendingSelection ?? lastSelection ?? view.selectedRange()
            pendingSelection = nil
            let edit = pendingEdit
            pendingEdit = nil
            if onMarkedText(in: view, before: before) { return }
            commit(view, before: before, nativeEdit: edit)
        }

        private func onMarkedText(in view: TextView, before: NSRange) -> Bool {
            guard parent.onTransaction != nil, view.settingMarkedText || view.hasMarkedText() else { return false }
            input.beginComposition(at: before)
            view.invalidateSyntaxColors()
            return true
        }

        @MainActor func finishComposition(in view: TextView) {
            guard !applyingExternalText, input.isComposing else { return }
            pendingSelection = nil
            pendingEdit = nil
            commit(view, before: view.selectedRange())
        }

        func cancelComposition(in view: TextView) -> Bool {
            guard let selection = input.cancelComposition() else { return false }
            let source = parent.text
            input = NoteMarkdownInput(source: source)
            applyingExternalText = true
            pendingSelection = nil
            pendingEdit = nil
            view.invalidateSyntaxColors()
            view.unmarkText()
            view.string = source
            view.setSelectedRange(selection)
            lastSelection = selection
            applyingExternalText = false
            view.updateSyntaxColors()
            view.updateMetadataLayout()
            parent.onSelection?(selection)
            return true
        }

        private func commit(_ view: TextView, before: NSRange,
                            nativeEdit: NoteMarkdownCompletion.Replacement? = nil) {
            let raw = view.string
            let selection = view.selectedRange()
            let (body, range) = input.commit(raw, before: before, after: selection,
                typed: view.typedMarkdownCharacter, nativeEdit: nativeEdit, normalize: parent.normalizeChecklistEdit, perform: parent.onTransaction)
            if !body.utf8.elementsEqual(raw.utf8) || range != selection {
                applyingExternalText = true
                if !body.utf8.elementsEqual(raw.utf8) {
                    view.invalidateSyntaxColors()
                    view.string = body
                }
                view.setSelectedRange(range)
                view.scrollRangeToVisible(range)
                applyingExternalText = false
            }
            lastSelection = range
            DispatchQueue.main.async { [weak self] in self?.parent.onSelection?(range) }
            if parent.onTransaction == nil { parent.text = body }
            view.updateSyntaxColors()
            view.updateMetadataLayout()
        }
    }
}
#endif
