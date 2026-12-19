#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A source-only responder: its accessory never follows focus into the title,
/// Find fields, or the visual editor.
struct IOSMarkdownTextEditor: UIViewRepresentable {
    @Environment(\.noteInsertionColor) private var noteInsertionColor
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    @Binding var focused: Bool
    let history: NoteHistoryCommands?
    let onBoundary: () -> Void
    private var onPasteAttachments: (([NSItemProvider]) -> Void)?
    private var prepareClipboardPaste: ((String, Data?) -> String)?
    private var bodyTitleGap: CGFloat = 0
    private var bodyTitleLines: Range<Int>?
    private var onBodyTitleBottom: ((CGFloat?) -> Void)?
    private var selectionRequest: MacNoteEditorRequest?
    private var onSelection: ((NSRange) -> Void)?
    private var normalizeChecklistEdit: ((String, NSRange) -> (String, NSRange))?
    private var matchesDisplay: ((String) -> Bool)?
    private var onTransaction: NoteMarkdownInput.Transaction?

    init(text: Binding<String>, focused: Binding<Bool>, history: NoteHistoryCommands?, onBoundary: @escaping () -> Void) {
        _text = text
        _focused = focused
        self.history = history
        self.onBoundary = onBoundary
    }

    func attachmentPaste(enabled: Bool, perform: @escaping ([NSItemProvider]) -> Void,
                         prepare: @escaping (String, Data?) -> String) -> Self {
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

    final class TextView: UITextView {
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
            if nativeEditDepth == 0, capturesSelection { beforeNativeEdit?(selectedRange) }
            nativeEditDepth += 1
            defer {
                nativeEditDepth -= 1
                if nativeEditDepth == 0, !settingMarkedText, markedTextRange == nil { afterNativeEdit?() }
            }
            action()
        }
        override func insertText(_ text: String) {
            let previous = typedMarkdownCharacter
            if nativeEditDepth == 0, !isPasting, !settingMarkedText, markedTextRange == nil, text.utf16.count == 1 {
                typedMarkdownCharacter = text
            }
            defer { typedMarkdownCharacter = previous }
            performNativeEdit { super.insertText(text) }
        }
        override func deleteBackward() {
            performNativeEdit { super.deleteBackward() }
        }
        override func replace(_ range: UITextRange, withText text: String) {
            performNativeEdit { super.replace(range, withText: text) }
        }
        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            performNativeEdit {
                let wasSettingMarkedText = settingMarkedText
                settingMarkedText = true
                defer { settingMarkedText = wasSettingMarkedText }
                super.setMarkedText(markedText, selectedRange: selectedRange)
            }
        }
        override func unmarkText() {
            performNativeEdit(capturesSelection: false) { super.unmarkText() }
        }
        var onBoundary: (() -> Void)?
        var pasteAttachments: (([NSItemProvider]) -> Void)?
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
        private var selectionRevealPending = false
        static let markdownSymbols = ["#", "*", "_", "`", "-", ">", "[", "]", "(", ")", "!", "~", "|", "\\"]
        private(set) var symbolItems: [UIBarButtonItem] = []

        override func caretRect(for position: UITextPosition) -> CGRect {
            IOSNoteTextEditor.TextView.textCaretRect(super.caretRect(for: position), in: self, at: position)
        }

        override var keyCommands: [UIKeyCommand]? {
            let undo = UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoNote))
            let redo = UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoNote))
            undo.wantsPriorityOverSystemBehavior = true
            redo.wantsPriorityOverSystemBehavior = true
            return (super.keyCommands ?? []) + [undo, redo]
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), isEditable, pasteAttachments != nil {
                let board = UIPasteboard.general
                if board.hasImages || board.contains(pasteboardTypes: [UTType.fileURL.identifier]) { return true }
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            isPasting = true
            defer { isPasting = false }
            onBoundary?()
            defer { onBoundary?() }
            let board = UIPasteboard.general
            if let data = board.data(forPasteboardType: IOSNoteTextEditor.TextView.markdownType),
               let markdown = String(data: data, encoding: .utf8) {
                insertText(prepareClipboardPaste?(markdown, board.data(forPasteboardType: NoteClipboard.attachmentType)) ?? markdown)
                return
            }
            let providers = board.itemProviders.filter {
                $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                    || $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            }
            if !providers.isEmpty, let pasteAttachments {
                pasteAttachments(providers)
                return
            }
            if let value = board.string { insertText(value) }
            else { super.paste(sender) }
        }

        @objc private func undoNote() { noteUndoManager.undo() }
        @objc private func redoNote() { noteUndoManager.redo() }

        func invalidateSyntaxColors() { syntaxColoring.invalidate() }

        func updateSyntaxColors() {
            let dark = darkSyntax
            syntaxColoring.update(text ?? "", dark: dark) { [weak self] spans in
                guard let self, !settingMarkedText, markedTextRange == nil, textStorage.length > 0 else { return }
                textStorage.beginEditing()
                textStorage.addAttribute(.foregroundColor, value: UIColor.label,
                                         range: NSRange(location: 0, length: textStorage.length))
                for span in spans {
                    textStorage.addAttribute(.foregroundColor, value: UIColor(span.tone.color(dark: dark)), range: span.range)
                }
                textStorage.endEditing()
            }
        }

        /// Paragraph spacing reserves metadata room without inserting a source
        /// character or replacing attributedText (which resets composition).
        func updateMetadataLayout() {
            let source = text ?? ""
            guard metadataSignature?.utf8.elementsEqual(source.utf8) != true || appliedGap != bodyTitleGap || appliedLines != bodyTitleLines else {
                reportTitleBottom()
                return
            }
            metadataSignature = source
            let hadGap = appliedGap > 0
            appliedGap = bodyTitleGap
            appliedLines = bodyTitleLines
            guard hadGap || appliedGap > 0 else { return }
            let full = NSRange(location: 0, length: textStorage.length)
            var oldRanges: [NSRange] = []
            textStorage.enumerateAttribute(Self.gapAttribute, in: full) { value, range, _ in
                if value != nil { oldRanges.append(range) }
            }
            textStorage.beginEditing()
            for range in oldRanges {
                textStorage.removeAttribute(Self.gapAttribute, range: range)
                textStorage.removeAttribute(.paragraphStyle, range: range)
            }
            titleRange = nil
            if bodyTitleGap > 0, let lines = bodyTitleLines,
               let ranges = Self.sourceTitleRanges(source, lines: lines) {
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = bodyTitleGap
                textStorage.addAttributes([.paragraphStyle: style, Self.gapAttribute: true], range: ranges.lastLine)
                titleRange = ranges.title
            }
            textStorage.endEditing()
            setNeedsLayout()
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

        override func layoutSubviews() {
            super.layoutSubviews()
            reportTitleBottom()
        }

        @objc func revealSelection() {
            scrollToSelection(onlyWhenFocused: true)
        }

        func scrollToSelection(onlyWhenFocused: Bool) {
            guard !onlyWhenFocused || isFirstResponder,
                  let position = position(from: beginningOfDocument, offset: NSMaxRange(selectedRange)) else { return }
            var ancestor = superview
            while let candidate = ancestor {
                if let scroll = candidate as? UIScrollView {
                    let caret = convert(caretRect(for: position).insetBy(dx: 0, dy: -12), to: scroll)
                    scroll.scrollRectToVisible(caret, animated: false)
                    return
                }
                ancestor = candidate.superview
            }
        }

        func revealSelectionAfterLayout() {
            guard !selectionRevealPending else { return }
            selectionRevealPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.selectionRevealPending = false
                self.revealSelection()
            }
        }

        func reportTitleBottom() {
            let bottom: CGFloat?
            if let range = titleRange, NSMaxRange(range) <= textStorage.length {
                layoutManager.ensureLayout(for: textContainer)
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                bottom = rect.maxY + textContainerInset.top - contentOffset.y
            } else { bottom = nil }
            guard bottom != reportedTitleBottom else { return }
            reportedTitleBottom = bottom
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedTitleBottom == bottom else { return }
                self.onBodyTitleBottom?(bottom)
            }
        }

        func installSymbols() {
            if UIDevice.current.userInterfaceIdiom == .pad {
                installSystemShortcuts()
            } else {
                installPhoneSymbols()
            }
        }

        private func insertSymbol(_ symbol: String) {
            guard isFirstResponder else { return }
            unmarkText()
            onBoundary?()
            insertText(symbol)
            onBoundary?()
            revealSelectionAfterLayout()
        }

        @objc private func insertShortcut(_ item: UIBarButtonItem) {
            guard Self.markdownSymbols.indices.contains(item.tag) else { return }
            insertSymbol(Self.markdownSymbols[item.tag])
        }

        private func installSystemShortcuts() {
            // Keep every symbol directly accessible in iPad's own shortcut bar.
            // A nil representative prevents UIKit from collapsing the symbols.
            inputAccessoryView = nil
            symbolItems = Self.markdownSymbols.enumerated().map { index, symbol in
                let item = UIBarButtonItem(title: symbol, style: .plain, target: self, action: #selector(insertShortcut(_:)))
                item.tag = index
                item.width = 44
                item.tintColor = .label
                item.accessibilityLabel = symbol
                item.accessibilityIdentifier = "markdown-symbol-\(index)"
                item.setTitleTextAttributes([.font: UIFont.monospacedSystemFont(ofSize: 18, weight: .regular)], for: .normal)
                return item
            }
            inputAssistantItem.leadingBarButtonGroups = [
                UIBarButtonItemGroup(barButtonItems: Array(symbolItems[..<7]), representativeItem: nil)
            ]
            inputAssistantItem.trailingBarButtonGroups = [
                UIBarButtonItemGroup(barButtonItems: Array(symbolItems[7...]), representativeItem: nil)
            ]
        }

        private func installPhoneSymbols() {
            let accessory = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
            accessory.autoresizingMask = .flexibleWidth
            accessory.accessibilityIdentifier = "markdown-keyboard-accessory"
            let scroll = UIScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.showsHorizontalScrollIndicator = false
            let stack = UIStackView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.spacing = 0
            accessory.addSubview(scroll)
            scroll.addSubview(stack)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: accessory.safeAreaLayoutGuide.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: accessory.safeAreaLayoutGuide.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: accessory.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: accessory.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -10),
                stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
            ])
            for (index, symbol) in Self.markdownSymbols.enumerated() {
                let button = UIButton(type: .system)
                var configuration = UIButton.Configuration.plain()
                configuration.title = symbol
                configuration.baseForegroundColor = .label
                configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                    var result = attributes
                    result.font = UIFontMetrics(forTextStyle: .body).scaledFont(
                        for: .monospacedSystemFont(ofSize: 18, weight: .regular), maximumPointSize: 26)
                    return result
                }
                button.configuration = configuration
                button.accessibilityLabel = symbol
                button.accessibilityIdentifier = "markdown-symbol-\(index)"
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                button.addAction(UIAction { [weak self] _ in
                    self?.insertSymbol(symbol)
                }, for: .touchUpInside)
                stack.addArrangedSubview(button)
            }
            inputAccessoryView = accessory
            // Undo/Redo already live in the note's navigation toolbar.
            inputAssistantItem.leadingBarButtonGroups = []
            inputAssistantItem.trailingBarButtonGroups = []
        }
    }

    func makeUIView(context: Context) -> TextView {
        let view = TextView()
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
        view.text = text
        let bodyFont = UIFont.preferredFont(forTextStyle: .body)
        view.font = UIFont(descriptor: bodyFont.fontDescriptor.withDesign(.monospaced) ?? bodyFont.fontDescriptor, size: 0)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        // Keep UIKit's input scrolling enabled while routing pan gestures to the note canvas.
        view.isScrollEnabled = true
        view.panGestureRecognizer.isEnabled = false
        view.contentInsetAdjustmentBehavior = .never
        NotificationCenter.default.addObserver(view, selector: #selector(TextView.revealSelection),
                                               name: UIResponder.keyboardDidShowNotification, object: nil)
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.accessibilityLabel = AppLocalization.locale.localized("Note Markdown")
        view.accessibilityIdentifier = "markdown-source-editor"
        view.installSymbols()
        return view
    }

    func updateUIView(_ view: TextView, context: Context) {
        view.tintColor = noteInsertionColor.map(UIColor.init)
        context.coordinator.parent = self
        view.darkSyntax = colorScheme == .dark
        view.pasteAttachments = onPasteAttachments
        view.prepareClipboardPaste = prepareClipboardPaste
        view.noteUndoManager.history = history
        view.onBoundary = onBoundary
        view.bodyTitleGap = bodyTitleGap
        view.bodyTitleLines = bodyTitleLines
        view.onBodyTitleBottom = onBodyTitleBottom
        let text = self.text
        let composingCurrentSource = context.coordinator.input.isComposing
            && (matchesDisplay?(context.coordinator.input.source)
                ?? context.coordinator.input.source.utf8.elementsEqual(text.utf8))
        if !(view.text ?? "").utf8.elementsEqual(text.utf8), !composingCurrentSource {
            let selection = NoteMarkdownInput.selection(view.selectedRange, adjustedFrom: (view.text ?? ""), to: text)
            // An external Undo/Redo wins over any unfinished IME composition.
            context.coordinator.applyingExternalText = true
            context.coordinator.pendingSelection = nil
            context.coordinator.pendingEdit = nil
            view.invalidateSyntaxColors()
            context.coordinator.input = NoteMarkdownInput(source: text)
            view.unmarkText()
            view.text = text
            let location = min(selection.location, (text as NSString).length)
            view.selectedRange = NSRange(location: location, length: min(selection.length, (text as NSString).length - location))
            context.coordinator.lastSelection = view.selectedRange
            context.coordinator.applyingExternalText = false
        }
        if !composingCurrentSource {
            view.updateSyntaxColors()
            view.updateMetadataLayout()
        }
        if let request = selectionRequest, request.id != context.coordinator.selectionRequestID {
            context.coordinator.selectionRequestID = request.id
            let start = min(max(0, request.range.location), view.text.utf16.count)
            view.selectedRange = NSRange(location: start, length: min(request.range.length, view.text.utf16.count - start))
            context.coordinator.lastSelection = view.selectedRange
            view.revealSelectionAfterLayout()
            if request.destinationHighlight {
                DispatchQueue.main.async { [weak view, coordinator = context.coordinator] in
                    guard let view, coordinator.selectionRequestID == request.id,
                          view.selectedRange.location == request.range.location,
                          let range = request.destinationLine(in: view.text as NSString) else { return }
                    view.scrollToSelection(onlyWhenFocused: false)
                    let origin = CGPoint(x: view.textContainerInset.left, y: view.textContainerInset.top)
                    let rects = NativeNoteMotion.noteRangeRects(range, layout: view.layoutManager,
                                                               container: view.textContainer, origin: origin)
                    NativeNoteMotion.highlight(rects, in: view.layer, color: view.tintColor.withAlphaComponent(0.28).cgColor)
                }
            }
        }
        if focused != view.isFirstResponder {
            // SwiftUI may still be laying out the destination after a mode change.
            DispatchQueue.main.async { [weak view, coordinator = context.coordinator] in
                guard let view else { return }
                if coordinator.parent.focused {
                    if view.window != nil { view.becomeFirstResponder() }
                } else { view.resignFirstResponder() }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: TextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(36, ceil(size.height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSMarkdownTextEditor
        var applyingExternalText = false
        var selectionRequestID: UUID?
        var pendingSelection: NSRange?
        var pendingEdit: NoteMarkdownCompletion.Replacement?
        var lastSelection: NSRange?
        var input: NoteMarkdownInput
        init(_ parent: IOSMarkdownTextEditor) {
            self.parent = parent
            input = NoteMarkdownInput(source: parent.text)
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if !applyingExternalText {
                if pendingSelection == nil { pendingSelection = textView.selectedRange }
                pendingEdit = .init(range: range, text: text)
            }
            return true
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            if !applyingExternalText, pendingSelection == nil {
                lastSelection = textView.selectedRange
                let range = textView.selectedRange
                if range.length == 0 { (textView as? TextView)?.revealSelectionAfterLayout() }
                DispatchQueue.main.async { [weak self] in self?.parent.onSelection?(range) }
            }
        }
        func textViewDidChange(_ textView: UITextView) {
            guard !applyingExternalText, let view = textView as? TextView else { return }
            let before = pendingSelection ?? lastSelection ?? view.selectedRange
            pendingSelection = nil
            let edit = pendingEdit
            pendingEdit = nil
            if parent.onTransaction != nil, view.settingMarkedText || view.markedTextRange != nil {
                input.beginComposition(at: before)
                view.invalidateSyntaxColors()
                return
            }
            commit(view, before: before, nativeEdit: edit)
        }

        func finishComposition(in view: TextView) {
            guard !applyingExternalText, input.isComposing else { return }
            pendingSelection = nil
            pendingEdit = nil
            commit(view, before: view.selectedRange)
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
            view.text = source
            view.selectedRange = selection
            lastSelection = selection
            applyingExternalText = false
            view.updateSyntaxColors()
            view.updateMetadataLayout()
            parent.onSelection?(selection)
            return true
        }

        private func commit(_ view: TextView, before: NSRange,
                            nativeEdit: NoteMarkdownCompletion.Replacement? = nil) {
            let raw = view.text ?? ""
            let selection = view.selectedRange
            let (body, range) = input.commit(raw, before: before, after: selection,
                typed: view.typedMarkdownCharacter, nativeEdit: nativeEdit, normalize: parent.normalizeChecklistEdit, perform: parent.onTransaction)
            if !body.utf8.elementsEqual(raw.utf8) || range != selection {
                applyingExternalText = true
                if !body.utf8.elementsEqual(raw.utf8) {
                    view.invalidateSyntaxColors()
                    view.text = body
                }
                view.selectedRange = range
                applyingExternalText = false
            }
            lastSelection = range
            DispatchQueue.main.async { [weak self] in self?.parent.onSelection?(range) }
            if parent.onTransaction == nil { parent.text = body }
            view.updateSyntaxColors()
            view.updateMetadataLayout()
            view.revealSelectionAfterLayout()
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) { (scrollView as? TextView)?.reportTitleBottom() }
        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.onBoundary()
            parent.focused = true
        }
        func textViewDidEndEditing(_ textView: UITextView) {
            parent.onBoundary()
            parent.focused = false
        }
    }
}
#endif
