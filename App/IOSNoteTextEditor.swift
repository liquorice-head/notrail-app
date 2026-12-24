#if os(iOS)
import NotesCore
import QuartzCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The same Markdown document and transactions as the Mac editor, owned by one
/// native responder so selections, deletion and the clipboard cross block edges.
struct IOSNoteTextEditor: UIViewRepresentable {
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.colorScheme) private var colorScheme
    let markdown: String
    var liveMarkdown: (() -> String)? = nil
    let request: MacNoteEditorRequest?
    let typingEdit: NoteCanvasEdit?
    let typingAttributes: AttributeContainer?
    var tableEditing: NoteTableEditing? = nil
    let onChange: (String) -> Void
    let onSelection: (MarkdownBlock?, AttributedString?, NSRange) -> Void
    let onFocus: (Bool) -> Void
    let onToggle: (MarkdownBlock) -> MarkdownBlock.ChecklistToggle?
    let onTable: (MarkdownBlock) -> Void
    var onDocumentSelection: (NSRange) -> Void = { _ in }
    var onTransaction: ((String, String, NSRange, NSRange, Bool) -> String)? = nil
    var onBoundary: () -> Void = {}
    var normalizeChecklistEdit: ((String, NSRange) -> (String, NSRange))? = nil
    var history: NoteHistoryCommands?
    var onFormat: ((NoteInlineStyle) -> Void)?
    var onLink: (() -> Void)?
    var onFind: (() -> Void)?
    var onPasteAttachments: (([NSItemProvider]) -> Void)?
    var excludesBodyTitle = true
    var hideCompletedChecklistItems = false
    var checklistAccent: UIColor?
    var editingAccent: UIColor?
    var checklistRemindersEnabled = false
    var onChecklistReminder: (MarkdownBlock) -> Void = { _ in }
    var bodyTitleGap: CGFloat = 0
    var onBodyTitleBottom: ((CGFloat?) -> Void)?
    var useSharedLinkCache = true
    var images: [UUID: CGImage] = [:]
    var hiddenImages: Set<UUID> = []
    var onOpenAttachment: (UUID) -> Void = { _ in }
    var makeAttachmentMenu: (UUID) -> UIMenu? = { _ in nil }
    var clipboardNoteID: UUID?
    var clipboardAttachments: [Attachment] = []
    var prepareClipboardPaste: ((String, Data?) -> String)?

    final class NoteUndoManager: UndoManager {
        var history: NoteHistoryCommands?
        override var canUndo: Bool { history?.canUndo ?? false }
        override var canRedo: Bool { history?.canRedo ?? false }
        override func undo() { history?.step(.undo) }
        override func redo() { history?.step(.redo) }
    }

    final class EditorView: UIView {
        let textView = TextView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(textView)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            if textView.frame != bounds { textView.frame = bounds }
        }
    }

    final class TextView: UITextView, UIGestureRecognizerDelegate {
        static let markdownType = "com.liquorice.notrail.markdown-fragment"
        let noteUndoManager = NoteUndoManager()
        override var undoManager: UndoManager? { noteUndoManager }
        var markdownSelection: (() -> String?)?
        var selectedSourceText: (() -> NSAttributedString?)?
        var prepareComposition: (() -> Void)?
        var attachmentClipboard: ((String) -> Data?)?
        var prepareClipboardPaste: ((String, Data?) -> String)?
        var pasteMarkdown: ((String) -> Bool)?
        var pasteRichText: ((NSAttributedString) -> Bool)?
        var pasteAttachments: (([NSItemProvider]) -> Bool)?
        var structuralTap: ((CGPoint, Bool) -> Bool)?
        var indentation: ((Bool) -> Bool)?
        var finishComposition: (() -> Void)?
        var format: ((NoteInlineStyle) -> Void)?
        var insertLink: (() -> Void)?
        var find: (() -> Void)?
        var tableRows: [NoteTextTableLayout.Row] = []
        var tableWidth: CGFloat = -1
        var tableEditing: NoteTableEditing?
        let tableHosts = NoteTableHosts()
        let codeBlocks = NoteCodeBlockLayout()
        var quoteAnchors: [NoteQuoteLayout.Anchor] = []
        var headingButtons: [UIButton] = []
        var headingAnchors: [NoteLinkPresentation.HeadingAnchor] = []
        var bodyTitleRange: NSRange?
        var onBodyTitleBottom: ((CGFloat?) -> Void)?
        private var reportedBodyTitleBottom: CGFloat?
        var toggleHeading: ((Int) -> Void)?
        var linkButtons: [UIButton] = []
        var linkAnchors: [NoteLinkPresentation.Anchor] = []
        let inlineLinks = NoteInlineLinkLayout()
        var checklistButtons: [(UIButton, NSRange)] = []
        private var reminderControls: [(button: UIButton, caption: UILabel?, prefix: NSRange, range: NSRange)] = []
        var toggleChecklist: ((Int) -> Void)?
        var openChecklistReminder: ((Int) -> Void)?
        var updatingComposition = false

        var motionLayer: CALayer? { window == nil ? nil : layer }

        var requestedFocus = false
        private var focusRequestID: UUID?

        override var intrinsicContentSize: CGSize {
            var size = super.intrinsicContentSize
            if let bottom = inlineLinks.bottom(in: self) {
                size.height = max(size.height, ceil(bottom) + 8)
            }
            return size
        }

        override func caretRect(for position: UITextPosition) -> CGRect {
            Self.textCaretRect(super.caretRect(for: position), in: self, at: position)
        }

        /// UIKit includes paragraph spacing (including the metadata reservation)
        /// in the insertion caret. Use the text's height and glyph baseline,
        /// including when a line mixes font sizes or contains an attachment.
        static func textCaretRect(_ native: CGRect, in view: UITextView, at position: UITextPosition) -> CGRect {
            var rect = native
            let storage = view.textStorage
            let offset = min(max(0, view.offset(from: view.beginningOfDocument, to: position)), storage.length)
            var index = offset
            if index > 0, index == storage.length || (storage.string as NSString).character(at: index) == 10 {
                index -= 1
            }
            let attributes = index < storage.length ? storage.attributes(at: index, effectiveRange: nil) : view.typingAttributes
            let font = attributes[.font] as? UIFont ?? view.typingAttributes[.font] as? UIFont
                ?? view.font ?? UIFont.preferredFont(forTextStyle: .body)
            let height = min(rect.height, ceil(font.lineHeight))
            let hasGlyph = offset < storage.length || (offset > 0 && (storage.string as NSString).character(at: offset - 1) != 10)
            if hasGlyph {
                let layout = view.layoutManager
                let glyph = layout.glyphIndexForCharacter(at: min(offset, storage.length - 1))
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                // caretRect uses content coordinates; scrolling is handled by the view bounds.
                let baseline = line.minY + layout.location(forGlyphAt: glyph).y
                    + view.textContainerInset.top
                rect.origin.y = max(rect.minY, baseline - font.ascender)
            }
            rect.size.height = height
            return rect
        }

        func requestFocus(_ focused: Bool, id: UUID) {
            requestedFocus = focused
            focusRequestID = id
            applyFocusRequest()
        }
        private func applyFocusRequest() {
            guard let id = focusRequestID else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.focusRequestID == id else { return }
                if self.requestedFocus {
                    guard self.window != nil else { return }
                    self.becomeFirstResponder()
                    self.revealCaret()
                } else if self.isFirstResponder { self.resignFirstResponder() }
            }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { applyFocusRequest() }
        }

        override var keyCommands: [UIKeyCommand]? {
            var commands = super.keyCommands ?? []
            let entries: [(String, UIKeyModifierFlags, Selector)] = [
                ("z", .command, #selector(undoNote)), ("z", [.command, .shift], #selector(redoNote)),
                ("b", .command, #selector(boldNote)), ("i", .command, #selector(italicNote)),
                ("u", .command, #selector(underlineNote)), ("k", .command, #selector(linkNote)),
                ("f", .command, #selector(findNote)), ("\t", [], #selector(indentNote)),
                ("\t", .shift, #selector(outdentNote))
            ]
            commands += entries.map { input, modifiers, action in
                let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
            return commands
        }
        @objc func revealCaret() {
            guard isFirstResponder, selectedRange.length == 0,
                  let position = position(from: beginningOfDocument, offset: selectedRange.location) else { return }
            var parent = superview
            while let candidate = parent {
                if let scroll = candidate as? UIScrollView {
                    let caret = convert(caretRect(for: position).insetBy(dx: 0, dy: -18), to: scroll)
                    scroll.scrollRectToVisible(caret, animated: false)
                    break
                }
                parent = candidate.superview
            }
        }
        @objc private func undoNote() { noteUndoManager.undo() }
        @objc private func redoNote() { noteUndoManager.redo() }
        @objc private func boldNote() { format?(.bold) }
        @objc private func italicNote() { format?(.italic) }
        @objc private func underlineNote() { format?(.underline) }
        @objc private func linkNote() { insertLink?() }
        @objc private func findNote() { find?() }
        @objc private func indentNote() { if indentation?(false) != true { insertText("\t") } }
        @objc private func outdentNote() { _ = indentation?(true) }

        override func copy(_ sender: Any?) {
            guard selectedRange.length > 0 else { return }
            let native = selectedSourceText?() ?? attributedText.attributedSubstring(from: selectedRange)
            var item: [String: Any] = [UTType.utf8PlainText.identifier: native.string]
            if let fragment = markdownSelection?() {
                item[Self.markdownType] = fragment.data(using: .utf8)
                if let data = attachmentClipboard?(fragment) { item[NoteClipboard.attachmentType] = data }
            }
            if native.length == 1,
               let attachment = native.attribute(.attachment, at: 0, effectiveRange: nil) as? NoteTextAttachment,
               attachment.isPicture, let image = attachment.image?.pngData() {
                item[UTType.png.identifier] = image
                item[UTType.utf8PlainText.identifier] = attachment.caption
            }
            if let rich = try? native.data(
                from: NSRange(location: 0, length: native.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                item[UTType.rtf.identifier] = rich
            }
            UIPasteboard.general.items = [item]
        }
        override func cut(_ sender: Any?) { copy(sender); insertText("") }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            // UITextView's default paste eligibility only considers text. Keep
            // image/file paste available through the standard menu and Cmd+V.
            if action == #selector(paste(_:)), isEditable, pasteAttachments != nil {
                let board = UIPasteboard.general
                if board.hasImages || board.contains(pasteboardTypes: [UTType.fileURL.identifier]) { return true }
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            let board = UIPasteboard.general
            if let fragment = board.data(forPasteboardType: Self.markdownType).flatMap({ String(data: $0, encoding: .utf8) }) {
                let prepared = prepareClipboardPaste?(fragment, board.data(forPasteboardType: NoteClipboard.attachmentType)) ?? fragment
                if pasteMarkdown?(prepared) == true { return }
            }
            let providers = board.itemProviders.filter {
                $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                    || $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            }
            if !providers.isEmpty, pasteAttachments?(providers) == true { return }
            if let data = board.data(forPasteboardType: UTType.rtf.identifier),
               let rich = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil),
               pasteRichText?(rich) == true { return }
            if let data = board.data(forPasteboardType: UTType.html.identifier),
               let rich = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.html], documentAttributes: nil),
               pasteRichText?(rich) == true { return }
            if let value = board.string { insertText(value) }
        }
        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            if markedTextRange == nil { prepareComposition?() }
            updatingComposition = true
            super.setMarkedText(markedText, selectedRange: selectedRange)
            updatingComposition = false
        }
        override func insertText(_ text: String) {
            super.insertText(text)
            finishComposition?()
        }
        override func unmarkText() { super.unmarkText(); finishComposition?() }

        func installLinkButtons(_ anchors: [NoteLinkPresentation.Anchor]) {
            linkButtons.forEach { $0.removeFromSuperview() }
            linkAnchors = anchors
            linkButtons = anchors.enumerated().map { index, anchor in
                let button = UIButton(type: .system)
                button.tag = index
                button.tintColor = .secondaryLabel
                updateLinkButton(button, for: anchor)
                button.accessibilityValue = anchor.key.url.host ?? anchor.key.url.absoluteString
                button.accessibilityIdentifier = "toggle-link-preview"
                button.addTarget(self, action: #selector(revealLink(_:)), for: .touchUpInside)
                addSubview(button)
                return button
            }
            setNeedsLayout()
        }
        private func updateLinkButton(_ button: UIButton, for anchor: NoteLinkPresentation.Anchor) {
            let expanded = inlineLinks.isExpanded(anchor)
            button.setImage(UIImage(systemName: expanded ? "chevron.down" : "chevron.right"), for: .normal)
            button.accessibilityLabel = AppLocalization.locale.localized(expanded ? "Collapse preview" : "Expand preview")
        }
        func installHeadingButtons(_ anchors: [NoteLinkPresentation.HeadingAnchor]) {
            var available = Dictionary(uniqueKeysWithValues: zip(headingAnchors.map(\.key), headingButtons))
            headingAnchors = anchors
            headingButtons = anchors.map { anchor in
                let button = available.removeValue(forKey: anchor.key) ?? UIButton(type: .system)
                button.tag = anchor.row
                button.setImage(UIImage(systemName: anchor.collapsed ? "chevron.right" : "chevron.down"), for: .normal)
                button.tintColor = .secondaryLabel
                button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold), forImageIn: .normal)
                button.accessibilityLabel = AppLocalization.locale.localized(anchor.collapsed ? "Expand Section" : "Collapse Section") + " " + anchor.title
                button.accessibilityValue = AppLocalization.locale.localized(anchor.collapsed ? "Collapsed" : "Expanded")
                button.accessibilityIdentifier = "heading-disclosure-\(anchor.row)"
                if button.superview !== self {
                    button.addTarget(self, action: #selector(tappedHeading(_:)), for: .touchUpInside)
                    addSubview(button)
                }
                return button
            }
            available.values.forEach { $0.removeFromSuperview() }
            setNeedsLayout()
        }
        @objc private func tappedHeading(_ sender: UIButton) { toggleHeading?(sender.tag) }

        var completionTint: UIColor?

        func installChecklistButtons(_ document: MacNoteDocument, presentation: NoteLinkPresentation?) {
            // Keep native controls alive across keystrokes. Recreating every
            // checkbox also rebuilds its accessibility and view hierarchy.
            var available = Dictionary(uniqueKeysWithValues: checklistButtons.map { ($0.0.tag, $0.0) })
            checklistButtons = document.parts.compactMap { part in
                guard case .checklist(let done) = part.block.kind, presentation?.isVisible(part.range) != false else { return nil }
                let button = available.removeValue(forKey: part.block.id) ?? UIButton(type: .system)
                button.tag = part.block.id
                NativeNoteMotion.resetCompletedButton(button.layer)
                button.setImage(UIImage(systemName: done ? "checkmark.circle.fill" : "circle"), for: .normal)
                button.tintColor = done ? completionTint : .secondaryLabel
                button.accessibilityLabel = AppLocalization.locale.localized(done ? "Mark as Incomplete" : "Mark as Complete")
                button.accessibilityValue = String(part.text.characters)
                button.accessibilityIdentifier = "checklist-item-\(part.block.id)"
                if button.superview !== self {
                    button.addTarget(self, action: #selector(tappedChecklist(_:)), for: .touchUpInside)
                    addSubview(button)
                }
                let range = NSRange(location: part.range.location, length: max(1, part.content.location - part.range.location))
                return (button, presentation?.displayRange(range) ?? range)
            }
            available.values.forEach { $0.removeFromSuperview() }
            setNeedsLayout()
        }
        @objc private func tappedChecklist(_ button: UIButton) { toggleChecklist?(button.tag) }
        func installChecklistReminderControls(_ document: MacNoteDocument, presentation: NoteLinkPresentation?,
                                    enabled: Bool) {
            for control in reminderControls {
                control.button.removeFromSuperview()
                control.caption?.removeFromSuperview()
            }
            reminderControls = []
            guard enabled else { return }
            reminderControls = document.parts.compactMap { part in
                guard case .checklist = part.block.kind, presentation?.isVisible(part.range) != false else { return nil }
                let summary = ChecklistReminderLayout.summary(for: part.block)
                let button = UIButton(type: .system)
                button.tag = part.block.id
                button.setImage(UIImage(systemName: "info.circle",
                                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 18)), for: .normal)
                button.tintColor = .secondaryLabel
                button.accessibilityLabel = AppLocalization.text("Reminder") + ", " + part.block.text
                button.accessibilityIdentifier = "checklist-reminder-\(part.block.id)"
                button.accessibilityValue = summary
                button.addTarget(self, action: #selector(tappedChecklistReminder(_:)), for: .touchUpInside)
                addSubview(button)
                let caption = summary.map { summary in
                    let label = UILabel()
                    label.text = "◷  " + summary
                    label.font = reminderCaptionFont
                    label.textColor = completionTint ?? tintColor
                    label.isUserInteractionEnabled = false
                    label.isAccessibilityElement = false
                    addSubview(label)
                    return label
                }
                let prefix = NSRange(location: part.range.location, length: part.content.location - part.range.location)
                return (button, caption, presentation?.displayRange(prefix) ?? prefix,
                        presentation?.displayRange(part.range) ?? part.range)
            }
        }

        @objc private func tappedChecklistReminder(_ button: UIButton) { openChecklistReminder?(button.tag) }

        var reminderCaptionFont: UIFont { .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection) }
        var reminderCaptionHeight: CGFloat { max(17, ceil(reminderCaptionFont.lineHeight)) }

        func reminderCaptionBottom() -> CGFloat? {
            guard let last = reminderControls.last(where: { $0.caption != nil }) else { return nil }
            return reminderCaptionTop(for: last.range) + reminderCaptionHeight
        }

        private func reminderCaptionTop(for range: NSRange) -> CGFloat {
            ChecklistReminderLayout.captionTop(for: range, layout: layoutManager, container: textContainer)
                + textContainerInset.top
        }

        override func tintColorDidChange() {
            super.tintColorDidChange()
            for control in reminderControls { control.caption?.textColor = completionTint ?? tintColor }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let width = max(1, bounds.width)
            if abs(tableWidth - width) > 0.5 {
                tableWidth = width
                NoteTextTableLayout.configure(tableRows, storage: textStorage, width: width, interactive: tableEditing != nil)
                layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: textStorage.length),
                                               actualCharacterRange: nil)
                invalidateIntrinsicContentSize()
                setNeedsDisplay()
            }
            layoutManager.ensureLayout(for: textContainer)
            NoteTextTableLayout.hideNativeGlyphs(tableRows, layout: layoutManager)
            tableHosts.layout(tableRows, editing: tableEditing, in: self, width: width)
            codeBlocks.layout(in: self)
            let titleBottom: CGFloat?
            if let range = bodyTitleRange, range.location >= 0, NSMaxRange(range) <= text.utf16.count {
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                titleBottom = codeBlocks.bottom(of: range, in: self) ?? (rect.maxY + textContainerInset.top)
            } else { titleBottom = nil }
            if titleBottom != reportedBodyTitleBottom {
                reportedBodyTitleBottom = titleBottom
                let report = onBodyTitleBottom
                DispatchQueue.main.async { report?(titleBottom) }
            }
            for (button, anchor) in zip(headingButtons, headingAnchors) {
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: anchor.range.location, length: min(1, anchor.range.length)), actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                button.frame = CGRect(x: rect.minX + textContainerInset.left - 25, y: rect.minY + textContainerInset.top,
                                      width: 24, height: max(24, min(32, rect.height)))
            }
            for (button, anchor) in zip(linkButtons, linkAnchors) {
                let glyphs = layoutManager.glyphRange(forCharacterRange: anchor.slot, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                button.frame = CGRect(x: rect.minX + textContainerInset.left, y: rect.minY + textContainerInset.top,
                                      width: 24, height: max(24, rect.height))
            }
            for (button, range) in checklistButtons { button.frame = checklistFrame(for: range) }
            for control in reminderControls {
                let mark = checklistFrame(for: control.prefix)
                control.button.frame = CGRect(x: bounds.width - 44, y: mark.midY - 22, width: 44, height: 44)
                if let caption = control.caption {
                    caption.frame = CGRect(x: mark.minX + 25, y: reminderCaptionTop(for: control.range),
                                           width: max(0, bounds.width - mark.minX - 69), height: reminderCaptionHeight)
                }
            }
            inlineLinks.layout(in: self)
        }
        func checklistFrame(for range: NSRange) -> CGRect {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            return CGRect(x: rect.minX + textContainerInset.left - 2, y: rect.minY + textContainerInset.top,
                          width: 25, height: max(24, rect.height))
        }

        override func draw(_ rect: CGRect) {
            // Caret geometry can trigger a fresh TextKit layout after layoutSubviews.
            // Hide the serialized table glyphs again before native text is drawn.
            layoutManager.ensureLayout(for: textContainer)
            NoteTextTableLayout.hideNativeGlyphs(tableRows, layout: layoutManager)
            codeBlocks.draw(in: self)
            super.draw(rect)
            let origin = CGPoint(x: textContainerInset.left, y: textContainerInset.top)
            NoteQuoteLayout.draw(quoteAnchors, layout: layoutManager, container: textContainer, origin: origin, dirty: rect)
            if tableEditing == nil {
                NoteTextTableLayout.draw(tableRows, layout: layoutManager, container: textContainer,
                    origin: origin, width: max(1, bounds.width))
            }
        }

        @objc private func revealLink(_ button: UIButton) {
            guard linkAnchors.indices.contains(button.tag) else { return }
            let anchor = linkAnchors[button.tag]
            inlineLinks.toggle(anchor, in: self)
            updateLinkButton(button, for: anchor)
        }
        @objc func tappedStructure(_ gesture: UITapGestureRecognizer) { _ = structuralTap?(gesture.location(in: self), true) }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if let target = touch.view,
               linkButtons.contains(where: { target.isDescendant(of: $0) })
                || inlineLinks.views.contains(where: { target.isDescendant(of: $0) })
                || checklistButtons.contains(where: { target.isDescendant(of: $0.0) })
                || reminderControls.contains(where: { target.isDescendant(of: $0.button) }) {
                return false
            }
            return structuralTap?(touch.location(in: self), false) == true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var owner: IOSNoteTextEditor
        var document: MacNoteDocument
        var presentation: NoteLinkPresentation?
        var updating = false
        var requestID: UUID?
        var compositionSelection: NSRange?
        private struct ChecklistMotion {
            let toggle: MarkdownBlock.ChecklistToggle
            let oldFrame: CGRect
            let sourceRow: Int
            let completing: Bool
        }
        private var checklistMotion: ChecklistMotion?
        var lastSelection: NSRange?
        var isFocused = false
        let headingState: NoteHeadingState
        var imageSignature: [UUID: ObjectIdentifier] = [:]
        var hiddenSignature: Set<UUID> = []
        var renderedPalette: AppSurfacePalette = .system
        var bodyTitleGapSignature: CGFloat = 0
        var hideCompletedChecklistItemsSignature = false
        var useSharedLinkCacheSignature = true
        var attachmentColorScheme: ColorScheme?

        init(_ owner: IOSNoteTextEditor) {
            self.owner = owner
            document = MacNoteDocument(owner.liveMarkdown?() ?? owner.markdown, images: owner.images, hidden: owner.hiddenImages, excludingBodyTitle: owner.excludesBodyTitle)
            headingState = NoteHeadingState(noteID: owner.clipboardNoteID)
        }
        // Customize UITextView's existing attachment menu so its native preview,
        // selection gestures and scrolling keep a single interaction owner.
        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem,
                      defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            guard case .textAttachment(let value) = textItem.content,
                  let attachment = value as? NoteTextAttachment else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }
            guard !attachment.isHidden, let menu = owner.makeAttachmentMenu(attachment.identifier) else { return nil }
            guard let image = attachment.image else { return UITextItem.MenuConfiguration(menu: menu) }
            let available = textView.window?.bounds.size ?? textView.bounds.size
            let maxHeight = min(280, available.height * 0.30)
            let scale = min(1, maxHeight / max(1, image.size.height), max(1, available.width - 48) / max(1, image.size.width))
            let preview = UIImageView(image: image)
            preview.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
            preview.contentMode = .scaleAspectFit
            preview.clipsToBounds = true
            preview.layer.cornerRadius = AppLayout.cornerRadius
            return UITextItem.MenuConfiguration(preview: .view(preview), menu: menu)
        }
        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                      defaultAction: UIAction) -> UIAction? {
            guard case .textAttachment(let value) = textItem.content,
                  let attachment = value as? NoteTextAttachment else { return defaultAction }
            guard !attachment.isHidden else { return nil }
            return UIAction { [weak self] _ in self?.owner.onOpenAttachment(attachment.identifier) }
        }
        func sourceSelection(_ view: TextView) -> NSRange {
            presentation?.sourceRange(view.selectedRange) ?? view.selectedRange
        }
        @discardableResult func reveal(_ range: NSRange, in view: TextView, selection: NSRange? = nil) -> Bool {
            let rows = presentation?.revealingRows(for: range) ?? []
            guard !rows.isEmpty else { return false }
            let selected = selection ?? sourceSelection(view)
            headingState.reveal(rows: rows, in: document)
            owner.onBoundary()
            install(document.source, in: view, selection: selected)
            reportSelection(view)
            return true
        }
        func activateChecklist(_ part: MacNoteDocument.Part, in view: TextView) {
            let frame = NativeNoteMotion.isEnabled
                ? view.checklistButtons.first(where: { $0.0.tag == part.block.id })?.0.frame
                : nil
            guard let toggle = owner.onToggle(part.block) else { return }
            checklistMotion = frame.map {
                ChecklistMotion(toggle: toggle, oldFrame: $0, sourceRow: part.block.id,
                                completing: part.block.kind == .checklist(false))
            }
        }

        func toggleHeading(_ row: Int, in view: TextView) {
            let original = document.source
            let key = presentation?.sections.first(where: { $0.row == row })?.key
            view.unmarkText()
            commitComposition(in: view)
            let currentRow = original.utf8.elementsEqual(document.source.utf8) ? row : key.flatMap { key in
                NoteHeadingFolding.sections(in: document.source, excludingBodyTitle: document.excludesBodyTitle)
                    .first(where: { $0.key == key })?.heading.id
            } ?? row
            guard let part = document.parts.first(where: { $0.block.id == currentRow }) else { return }
            owner.onBoundary()
            var selected = sourceSelection(view)
            let expanding = presentation?.sections.first(where: { $0.row == currentRow })?.collapsed == true
            if NativeNoteMotion.isEnabled, let layer = view.motionLayer {
                NativeNoteMotion.reflow(layer, scale: view.traitCollection.displayScale)
            }
            let toggled = headingState.toggle(row: currentRow, in: document)
            let next = NoteLinkPresentation(document, collapsedHeadings: headingState.collapsedRows(in: document), compactLinks: !isFocused,
                                        bodyTitleGap: owner.bodyTitleGap,
                                        hideCompletedChecklistItems: owner.hideCompletedChecklistItems && !isFocused)
            if next.intersectsHidden(selected) { selected = NSRange(location: NSMaxRange(part.content), length: 0) }
            install(document.source, in: view, selection: selected, preparedPresentation: next)
            if NativeNoteMotion.isEnabled,
               let button = view.headingButtons.first(where: { $0.tag == currentRow }) {
                NativeNoteMotion.disclose(button.layer, expanding: expanding)
            }
            if isFocused { reportSelection(view) }
            if toggled { AppHaptics.play(.selection) }
        }

        func install(_ body: String, in view: TextView, selection: NSRange? = nil,
                     preparedPresentation: NoteLinkPresentation? = nil) {
            updating = true
            defer { updating = false }
            let changedBody = !document.source.utf8.elementsEqual(body.utf8)
            let motion = changedBody ? checklistMotion.flatMap { motion in
                MarkdownFrontMatter.body(in: motion.toggle.body).utf8
                    .elementsEqual(MarkdownFrontMatter.body(in: body).utf8) ? motion : nil
            } : nil
            if changedBody { checklistMotion = nil }
            let selected = selection ?? presentation?.sourceRange(view.selectedRange) ?? view.selectedRange
            if preparedPresentation == nil {
                var next = document
                let traits = view.traitCollection.modifyingTraits {
                    $0.userInterfaceStyle = owner.colorScheme == .dark ? .dark : .light
                }
                // The file card is rasterized before UIKit lays out the text view.
                traits.performAsCurrent {
                    next = MacNoteDocument(body, images: owner.images, hidden: owner.hiddenImages,
                                           excludingBodyTitle: owner.excludesBodyTitle, reusing: document)
                }
                if changedBody { headingState.reconcile(from: document, to: next) }
                document = next
                imageSignature = owner.images.mapValues { ObjectIdentifier($0) }
                hiddenSignature = owner.hiddenImages
                bodyTitleGapSignature = owner.bodyTitleGap
                hideCompletedChecklistItemsSignature = owner.hideCompletedChecklistItems
                useSharedLinkCacheSignature = owner.useSharedLinkCache
                attachmentColorScheme = owner.colorScheme
            }
            let hideCompleted = owner.hideCompletedChecklistItems && !isFocused
            presentation = preparedPresentation ?? NoteLinkPresentation(document,
                collapsedHeadings: headingState.collapsedRows(in: document), compactLinks: !isFocused,
                bodyTitleGap: owner.bodyTitleGap, hideCompletedChecklistItems: hideCompleted)
            if let motion, NativeNoteMotion.isEnabled,
               (motion.sourceRow != motion.toggle.destinationRow || hideCompleted), let layer = view.motionLayer {
                NativeNoteMotion.reflow(layer, scale: view.traitCollection.displayScale)
            }
            let display = NSMutableAttributedString(attributedString: presentation?.attributed ?? document.attributed)
            display.applySemanticColors(owner.surfaces)
            renderedPalette = owner.surfaces
            for part in document.parts {
                if case .checklist(let done) = part.block.kind, presentation?.isVisible(part.range) != false {
                    if owner.checklistRemindersEnabled {
                        let fullRange = presentation?.displayRange(part.range) ?? part.range
                        let showsCaption = !done && part.block.checklistReminder != nil
                        ChecklistReminderLayout.addSpace(in: display, at: fullRange,
                                                          captionHeight: showsCaption ? view.reminderCaptionHeight : 0)
                    }
                    let range = NSRange(location: part.range.location, length: part.content.location - part.range.location)
                    display.addAttribute(.foregroundColor, value: UIColor.clear, range: presentation?.displayRange(range) ?? range)
                }
            }
            updateCapitalization(in: view, at: selected.location)
            // Keep UIKit's insertion and sentence context when only the rich
            // attributes need updating. Structural edits still replace the text.
            if isFocused, display.string.utf8.elementsEqual(view.text.utf8) {
                let storage = view.textStorage
                storage.beginEditing()
                display.enumerateAttributes(in: NSRange(location: 0, length: display.length)) { attributes, range, _ in
                    storage.setAttributes(attributes, range: range)
                }
                storage.endEditing()
            } else {
                view.attributedText = display
            }
            let displayed = presentation?.displayRange(selected) ?? selected
            let start = min(max(0, displayed.location), view.text.utf16.count)
            let selection = NSRange(location: start, length: min(displayed.length, view.text.utf16.count - start))
            if view.selectedRange != selection { view.selectedRange = selection }
            view.typingAttributes = [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label]
            view.onBodyTitleBottom = owner.onBodyTitleBottom
            view.bodyTitleRange = owner.bodyTitleGap > 0
                ? presentation?.bodyTitleRange : nil
            let anchors = presentation?.anchors ?? []
            view.inlineLinks.install(anchors, in: view, useSharedCache: owner.useSharedLinkCache,
                bodyTitleRange: view.bodyTitleRange, bodyTitleGap: owner.bodyTitleGap)
            view.installLinkButtons(anchors)
            view.installHeadingButtons(presentation?.headingAnchors ?? [])
            view.quoteAnchors = presentation?.quoteAnchors ?? []
            view.codeBlocks.install(presentation?.codeAnchors ?? [], in: view)
            view.completionTint = owner.checklistAccent
            view.installChecklistButtons(document, presentation: presentation)
            view.installChecklistReminderControls(document, presentation: presentation, enabled: owner.checklistRemindersEnabled)
            view.tableEditing = owner.tableEditing
            view.tableRows = NoteTextTableLayout.rows(in: document, map: { presentation?.displayRange($0) ?? $0 }).filter { $0.range.length > 0 }
            let width = view.bounds.width
            if width > 0 {
                view.tableWidth = width
                NoteTextTableLayout.configure(view.tableRows, storage: view.textStorage, width: width, interactive: view.tableEditing != nil)
                view.layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: view.textStorage.length),
                                                    actualCharacterRange: nil)
            } else {
                view.tableWidth = -1
            }
            view.invalidateIntrinsicContentSize()
            if let motion, NativeNoteMotion.isEnabled,
               let layer = view.motionLayer, motion.completing {
                let destination = view.checklistButtons.first { $0.0.tag == motion.toggle.destinationRow }
                let frame = destination.map { view.checklistFrame(for: $0.1) }
                if let destination { NativeNoteMotion.revealCompletedButton(destination.0.layer) }
                NativeNoteMotion.checkmark(from: motion.oldFrame, to: frame, in: layer,
                                           accent: (view.completionTint ?? view.tintColor).cgColor, ink: UIColor.systemBackground.resolvedColor(with: view.traitCollection).cgColor)
            }
        }
        func publish(_ body: String, in view: TextView, before: NSRange, after: NSRange, typing: Bool = true) {
            let previous = document.source
            let (body, after) = owner.normalizeChecklistEdit?(body, after) ?? (body, after)
            install(body, in: view, selection: after)
            reveal(after, in: view, selection: after)
            if let transaction = owner.onTransaction {
                let committed = transaction(previous, body, before, after, typing)
                if !document.source.utf8.elementsEqual(committed.utf8), !document.adoptFrontMatterSource(committed) {
                    install(committed, in: view, selection: after)
                    reveal(after, in: view, selection: after)
                }
            } else { owner.onChange(body) }
            reportSelection(view)
            DispatchQueue.main.async { [weak view] in view?.revealCaret() }
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            guard !updating, let view = textView as? TextView else { return false }
            if view.markedTextRange != nil || view.updatingComposition || compositionSelection != nil {
                if compositionSelection == nil { compositionSelection = sourceSelection(view) }
                return true
            }
            let sourceRange = presentation?.sourceRange(range) ?? range
            if presentation?.intersectsHidden(sourceRange) == true {
                reveal(sourceRange, in: view)
                return false
            }
            if let part = document.part(at: sourceRange.location), part.block.kind == .table,
               NSMaxRange(sourceRange) <= NSMaxRange(part.range), sourceRange != part.range {
                owner.onTable(part.block); return false
            }
            // Vetoing every letter keeps the software keyboard shifted after
            // Return. Let UIKit consume Shift and commit through the native path.
            if isFocused, view.autocapitalizationType == .sentences, range == view.selectedRange, range.length == 0,
               replacement.first?.isLetter == true, replacement.count == 1 {
                compositionSelection = sourceRange
                return true
            }
            guard let edited = document.replacing(sourceRange, with: replacement, typingEdit: owner.typingEdit,
                                                 typingAttributes: owner.typingAttributes) else { return false }
            publish(edited.body, in: view, before: sourceSelection(view), after: NSRange(location: edited.caret, length: 0))
            return false
        }
        func textViewDidChange(_ textView: UITextView) {
            guard !updating, let view = textView as? TextView else { return }
            if view.markedTextRange != nil || view.updatingComposition {
                if compositionSelection == nil { compositionSelection = lastSelection ?? sourceSelection(view) }
                return
            }
            commitComposition(in: view)
        }
        func commitComposition(in view: TextView) {
            guard !updating, view.markedTextRange == nil, !view.updatingComposition else { return }
            // Folded sections and link preview slots are never source edits.
            guard isFocused else {
                compositionSelection = nil
                return
            }
            let before = compositionSelection ?? lastSelection ?? sourceSelection(view)
            compositionSelection = nil
            let baseline = presentation?.attributed.string ?? document.attributed.string
            guard !(view.text ?? "").utf8.elementsEqual(baseline.utf8) else { return }
            // A prefix diff puts repeated letters on the wrong side of a style
            // boundary. UIKit can also insert without calling shouldChangeTextIn.
            // Use its actual caret when the buffer confirms a pure insertion.
            let insertedLength = view.textStorage.length - baseline.utf16.count
            let caret = view.selectedRange
            if insertedLength > 0, caret.length == 0, caret.location >= insertedLength,
               caret.location <= view.textStorage.length {
                let insertion = NSRange(location: caret.location - insertedLength, length: 0)
                let added = (view.text as NSString).substring(with: NSRange(location: insertion.location, length: insertedLength))
                let target = presentation?.sourceRange(insertion) ?? insertion
                if (baseline as NSString).replacingCharacters(in: insertion, with: added).utf8.elementsEqual(view.text.utf8),
                   let edited = document.replacing(target, with: added, typingEdit: owner.typingEdit,
                                                   typingAttributes: owner.typingAttributes) {
                    publish(edited.body, in: view, before: before, after: NSRange(location: edited.caret, length: 0))
                    return
                }
            }
            let old = Array(baseline), new = Array(view.text ?? "")
            var prefix = 0, suffix = 0
            while prefix < min(old.count, new.count),
                  String(old[prefix]).utf8.elementsEqual(String(new[prefix]).utf8) { prefix += 1 }
            while suffix < min(old.count, new.count) - prefix,
                  String(old[old.count - suffix - 1]).utf8.elementsEqual(String(new[new.count - suffix - 1]).utf8) { suffix += 1 }
            let range = NSRange(location: String(old.prefix(prefix)).utf16.count,
                                length: String(old[prefix..<(old.count - suffix)]).utf16.count)
            let sourceRange = presentation?.sourceRange(range) ?? range
            guard let edited = document.replacing(sourceRange, with: String(new[prefix..<(new.count - suffix)]),
                                                 typingEdit: owner.typingEdit, typingAttributes: owner.typingAttributes) else { return }
            publish(edited.body, in: view, before: before, after: NSRange(location: edited.caret, length: 0))
        }
        func textViewDidBeginEditing(_ textView: UITextView) {
            guard let view = textView as? TextView else { return }
            isFocused = true
            install(document.source, in: view)
            owner.onFocus(true)
            reportSelection(view)
        }
        func textViewDidEndEditing(_ textView: UITextView) {
            guard let view = textView as? TextView else { return }
            view.requestedFocus = false
            view.unmarkText()
            commitComposition(in: view)
            isFocused = false
            install(document.source, in: view)
            owner.onFocus(false)
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !updating, compositionSelection == nil, let view = textView as? TextView, view.isFirstResponder else { return }
            reportSelection(view, userInitiated: true)
        }
        func reportSelection(_ view: TextView, userInitiated: Bool = false) {
            let range = sourceSelection(view)
            updateCapitalization(in: view, at: range.location)
            if userInitiated, lastSelection != range { owner.onBoundary() }
            lastSelection = range
            owner.onDocumentSelection(range)
            if let selected = document.selection(range) { owner.onSelection(selected.block, selected.text, selected.range) }
            else { owner.onSelection(nil, nil, range) }
        }
        func updateCapitalization(in view: TextView, at location: Int? = nil) {
            guard view.markedTextRange == nil, compositionSelection == nil else { return }
            let part = document.part(at: location ?? sourceSelection(view).location)
            let kind = if part == nil || part?.placeholder == true,
                          let intent = owner.typingEdit, intent.savedBody.utf8.elementsEqual(document.source.utf8) {
                intent.kind
            } else {
                part?.block.kind ?? .paragraph
            }
            let capitalization: UITextAutocapitalizationType = if case .checklist = kind { .none } else { .sentences }
            guard view.autocapitalizationType != capitalization else { return }
            view.autocapitalizationType = capitalization
            guard view.isFirstResponder else { return }
            // Reloading input views can lay out SwiftUI again while it is
            // updating this text view, for example after a hardware Undo.
            DispatchQueue.main.async { [weak view] in
                guard let view, view.isFirstResponder, view.autocapitalizationType == capitalization,
                      view.markedTextRange == nil else { return }
                view.reloadInputViews()
                // The caret can stay put when formatting an empty paragraph.
                // Refresh the keyboard's context even in that case.
                view.inputDelegate?.selectionWillChange(view)
                view.inputDelegate?.selectionDidChange(view)
            }
        }
        func paste(_ fragment: String, in view: TextView) -> Bool {
            let selected = sourceSelection(view)
            if presentation?.intersectsHidden(selected) == true {
                reveal(selected, in: view)
                return true
            }
            guard let edited = document.pastingMarkdown(fragment, in: selected) else { return false }
            publish(edited.body, in: view, before: sourceSelection(view), after: NSRange(location: edited.caret, length: 0), typing: false)
            return true
        }
        func indent(_ outdent: Bool, in view: TextView) -> Bool {
            let selected = sourceSelection(view)
            if presentation?.intersectsHidden(selected) == true {
                reveal(selected, in: view)
                return true
            }
            guard let edited = document.indenting(selected, outdent: outdent) else { return false }
            publish(edited.body, in: view, before: sourceSelection(view), after: edited.range, typing: false)
            return true
        }
        func structuralTap(at point: CGPoint, in view: TextView, perform: Bool) -> Bool {
            if let attachment = NoteTextAttachment.hit(in: view.attributedText, layout: view.layoutManager,
                    container: view.textContainer,
                    point: CGPoint(x: point.x - view.textContainerInset.left, y: point.y - view.textContainerInset.top)) {
                if perform { owner.onOpenAttachment(attachment.identifier) }
                return true
            }
            guard let position = view.closestPosition(to: point) else { return false }
            let displayIndex = view.offset(from: view.beginningOfDocument, to: position)
            let index = presentation?.sourceRange(NSRange(location: displayIndex, length: 0)).location ?? displayIndex
            guard let part = document.part(at: index), presentation?.isVisible(part.range) != false else { return false }
            if part.attachmentID != nil { return false }
            if case .checklist = part.block.kind, index < part.content.location {
                if perform { activateChecklist(part, in: view) }
                return true
            }
            if part.block.kind == .table { if perform { owner.onTable(part.block) }; return true }
            return false
        }
    }

    func attachmentClipboard(noteID: UUID?, attachments: [Attachment], prepare: @escaping (String, Data?) -> String) -> Self {
        var copy = self
        copy.clipboardNoteID = noteID
        copy.clipboardAttachments = attachments
        copy.prepareClipboardPaste = prepare
        return copy
    }
    func inlineImages(_ images: [UUID: CGImage], hidden: Set<UUID>, onOpen: @escaping (UUID) -> Void) -> Self {
        var copy = self
        copy.images = images
        copy.hiddenImages = hidden
        copy.onOpenAttachment = onOpen
        return copy
    }

    func attachmentMenu(_ make: @escaping (UUID) -> UIMenu?) -> Self {
        var copy = self
        copy.makeAttachmentMenu = make
        return copy
    }

    func liveSource(_ source: @escaping () -> String) -> Self { var copy = self; copy.liveMarkdown = source; return copy }

    func headingFolding(excludingBodyTitle: Bool) -> Self {
        var editor = self
        editor.excludesBodyTitle = excludingBodyTitle
        return editor
    }

    func editingAccent(_ color: Color?) -> Self {
        var copy = self
        copy.editingAccent = color.map(UIColor.init)
        return copy
    }

    func checklistAccent(_ color: Color?) -> Self {
        var copy = self
        copy.checklistAccent = color.map(UIColor.init)
        return copy
    }

    func checklistReminders(enabled: Bool, onOpen: @escaping (MarkdownBlock) -> Void) -> Self {
        var copy = self
        copy.checklistRemindersEnabled = enabled
        copy.onChecklistReminder = onOpen
        return copy
    }

    func hidingCompletedChecklistItems(_ hidden: Bool) -> Self {
        var copy = self
        copy.hideCompletedChecklistItems = hidden
        return copy
    }

    func bodyTitleMetadata(gap: CGFloat, onTitleBottom: @escaping (CGFloat?) -> Void) -> Self {
        var editor = self
        editor.bodyTitleGap = max(0, gap)
        editor.onBodyTitleBottom = onTitleBottom
        return editor
    }

    func sharedLinkCache(_ enabled: Bool) -> Self { var copy = self; copy.useSharedLinkCache = enabled; return copy }
    func keyboardActions(history: NoteHistoryCommands?, format: @escaping (NoteInlineStyle) -> Void,
                         link: @escaping () -> Void, find: @escaping () -> Void) -> Self {
        var copy = self
        copy.history = history
        copy.onFormat = format
        copy.onLink = link
        copy.onFind = find
        return copy
    }
    func attachmentPaste(enabled: Bool, perform: @escaping ([NSItemProvider]) -> Void) -> Self {
        var copy = self
        copy.onPasteAttachments = enabled ? perform : nil
        return copy
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> EditorView {
        let editor = EditorView()
        let view = editor.textView
        view.delegate = context.coordinator
        view.codeBlocks.prepareCopy = { [weak view] in
            guard let view else { return }
            if view.markedTextRange != nil { view.unmarkText() }
            else { view.finishComposition?() }
        }
        view.isEditable = true
        view.isSelectable = true
        view.linkTextAttributes = [:]
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.inputAssistantItem.leadingBarButtonGroups = []
        view.inputAssistantItem.trailingBarButtonGroups = []
        view.accessibilityIdentifier = "note-document-editor"
        view.accessibilityLabel = AppLocalization.locale.localized("Note Text")
        view.noteUndoManager.disableUndoRegistration()
        NotificationCenter.default.addObserver(view, selector: #selector(TextView.revealCaret),
                                               name: UIResponder.keyboardDidShowNotification, object: nil)
        let coordinator = context.coordinator
        view.attachmentClipboard = { [weak coordinator] fragment in
            guard let owner = coordinator?.owner else { return nil }
            return NoteClipboard.encode(markdown: fragment, sourceNoteID: owner.clipboardNoteID, attachments: owner.clipboardAttachments)
        }
        view.prepareClipboardPaste = { [weak coordinator] fragment, data in
            coordinator?.owner.prepareClipboardPaste?(fragment, data) ?? fragment
        }
        view.markdownSelection = { [weak coordinator, weak view] in
            guard let coordinator, let view else { return nil }
            return coordinator.document.markdownFragment(in: coordinator.presentation?.sourceRange(view.selectedRange) ?? view.selectedRange)
        }
        view.selectedSourceText = { [weak coordinator, weak view] in
            guard let coordinator, let view else { return nil }
            let range = coordinator.sourceSelection(view)
            guard range.location != NSNotFound, NSMaxRange(range) <= coordinator.document.attributed.length else { return nil }
            return coordinator.document.attributed.attributedSubstring(from: range)
        }
        view.prepareComposition = { [weak coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.reveal(coordinator.sourceSelection(view), in: view)
        }
        view.pasteMarkdown = { [weak coordinator, weak view] fragment in
            guard let coordinator, let view else { return false }; return coordinator.paste(fragment, in: view)
        }
        view.pasteRichText = { [weak coordinator, weak view] native in
            guard let coordinator, let view, let rich = MacNoteDocument.richText(native) else { return false }
            return coordinator.paste(NoteInlineText.markdown(rich), in: view)
        }
        view.toggleHeading = { [weak coordinator, weak view] row in
            guard let coordinator, let view else { return }
            coordinator.toggleHeading(row, in: view)
        }
        view.openChecklistReminder = { [weak coordinator = context.coordinator] row in
            guard let coordinator,
                  let part = coordinator.document.parts.first(where: { $0.block.id == row }) else { return }
            coordinator.owner.onChecklistReminder(part.block)
        }
        view.toggleChecklist = { [weak coordinator, weak view] row in
            guard let coordinator, let view,
                  let part = coordinator.document.parts.first(where: { $0.block.id == row }) else { return }
            coordinator.activateChecklist(part, in: view)
        }
        view.indentation = { [weak coordinator, weak view] outdent in
            guard let coordinator, let view else { return false }; return coordinator.indent(outdent, in: view)
        }
        view.finishComposition = { [weak coordinator, weak view] in if let view { coordinator?.commitComposition(in: view) } }
        view.structuralTap = { [weak coordinator, weak view] point, perform in
            guard let coordinator, let view else { return false }; return coordinator.structuralTap(at: point, in: view, perform: perform)
        }
        let tap = UITapGestureRecognizer(target: view, action: #selector(TextView.tappedStructure(_:)))
        tap.delegate = view
        view.addGestureRecognizer(tap)
        view.tintColor = editingAccent
        coordinator.install(liveMarkdown?() ?? markdown, in: view)
        return editor
    }
    func updateUIView(_ editor: EditorView, context: Context) {
        let view = editor.textView
        // Queued SwiftUI renders can still contain text from before native input.
        let markdown = liveMarkdown?() ?? markdown
        let coordinator = context.coordinator
        let checklistRemindersChanged = coordinator.owner.checklistRemindersEnabled != checklistRemindersEnabled
        let checklistAccentChanged = coordinator.owner.checklistAccent != checklistAccent
        if coordinator.owner.editingAccent != editingAccent { view.tintColor = editingAccent }
        coordinator.owner = self
        view.tableEditing = tableEditing
        if !view.tableRows.isEmpty { view.setNeedsLayout() }
        view.noteUndoManager.history = history
        view.format = onFormat
        view.insertLink = onLink
        view.find = onFind
        view.onBodyTitleBottom = onBodyTitleBottom
        view.pasteAttachments = onPasteAttachments.map { action in { providers in action(providers); return true } }
        let acceptedPasteTypes = [UTType.text.identifier, TextView.markdownType]
            + (onPasteAttachments == nil ? [] : [UTType.image.identifier, UTType.fileURL.identifier])
        if view.pasteConfiguration?.acceptableTypeIdentifiers != acceptedPasteTypes {
            view.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: acceptedPasteTypes)
        }
        if view.markedTextRange == nil, coordinator.compositionSelection == nil {
            let proseNeedsRefresh = !coordinator.document.source.utf8.elementsEqual(markdown.utf8)
                && !coordinator.document.adoptFrontMatterSource(markdown)
            if proseNeedsRefresh || coordinator.document.excludesBodyTitle != excludesBodyTitle
                || coordinator.bodyTitleGapSignature != bodyTitleGap
                || coordinator.imageSignature != images.mapValues({ ObjectIdentifier($0) })
                || coordinator.hiddenSignature != hiddenImages || coordinator.useSharedLinkCacheSignature != useSharedLinkCache
                || coordinator.attachmentColorScheme != colorScheme
                || coordinator.hideCompletedChecklistItemsSignature != hideCompletedChecklistItems
                || checklistRemindersChanged || checklistAccentChanged || coordinator.renderedPalette != surfaces {
                coordinator.install(markdown, in: view)
            }
        }
        if let request, request.id != coordinator.requestID {
            coordinator.requestID = request.id
            if request.focus {
                coordinator.isFocused = true
                coordinator.install(markdown, in: view)
            }
            let part = coordinator.document.parts.first { $0.block.id == request.row }
            let start = request.row == nil ? 0 : part?.content.location ?? coordinator.document.attributed.length
            let length = request.row == nil ? coordinator.document.attributed.length : part?.content.length ?? 0
            let offset = min(request.range.location, length)
            let sourceRange = NSRange(location: start + offset, length: min(request.range.length, length - offset))
            if request.focus { coordinator.reveal(sourceRange, in: view, selection: sourceRange) }
            let displayedRange = coordinator.presentation?.displayRange(sourceRange) ?? sourceRange
            if request.destinationHighlight {
                let target = part?.content ?? coordinator.document.part(at: sourceRange.location)?.content ?? sourceRange
                let displayedTarget = coordinator.presentation?.displayRange(target) ?? target
                DispatchQueue.main.async { [weak view, weak coordinator] in
                    guard let view, coordinator?.requestID == request.id, let layer = view.motionLayer else { return }
                    let rects = NativeNoteMotion.noteRangeRects(displayedTarget, layout: view.layoutManager, container: view.textContainer,
                                                               origin: CGPoint(x: view.textContainerInset.left, y: view.textContainerInset.top))
                    NativeNoteMotion.highlight(rects, in: layer, color: view.tintColor.withAlphaComponent(0.28).cgColor)
                }
            }
            coordinator.updating = true
            view.selectedRange = displayedRange
            coordinator.updating = false
            coordinator.updateCapitalization(in: view)
            view.requestFocus(request.focus, id: request.id)
            if request.focus {
                // Restoring a caret after Undo/Redo suppresses native selection
                // callbacks above. Restore the toolbar context after focus too.
                DispatchQueue.main.async { [weak view, weak coordinator] in
                    guard let view, let coordinator, coordinator.requestID == request.id,
                          view.requestedFocus, view.isFirstResponder else { return }
                    coordinator.reportSelection(view)
                }
            }
        }
        coordinator.updateCapitalization(in: view)
    }
    static func dismantleUIView(_ editor: EditorView, coordinator: Coordinator) {
        let view = editor.textView
        view.tableHosts.removeAll()
        view.unmarkText()
        coordinator.commitComposition(in: view)
        view.inlineLinks.install([], in: view, useSharedCache: false, bodyTitleRange: nil, bodyTitleGap: 0)
        view.delegate = nil
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView editor: EditorView, context: Context) -> CGSize? {
        let view = editor.textView
        let width = max(1, proposal.width ?? (view.bounds.width > 0 ? view.bounds.width : 600))
        if abs(view.tableWidth - width) > 0.5 {
            view.tableWidth = width
            NoteTextTableLayout.configure(view.tableRows, storage: view.textStorage, width: width, interactive: view.tableEditing != nil)
            view.layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: view.textStorage.length),
                                                actualCharacterRange: nil)
            view.setNeedsDisplay()
        }
        if NoteTextAttachment.fit(in: view.attributedText, width: width) {
            view.layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: view.attributedText.length), actualCharacterRange: nil)
        }
        var height = max(36, ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
        height = max(height, ceil(view.codeBlocks.requiredHeight(in: view)))
        if let bottom = view.reminderCaptionBottom() { height = max(height, ceil(bottom) + 8) }
        if let bottom = view.inlineLinks.bottom(in: view) {
            height = max(height, ceil(bottom) + 8)
        }
        if bodyTitleGap > 0, let title = view.bodyTitleRange {
            view.layoutManager.ensureLayout(for: view.textContainer)
            let glyphs = view.layoutManager.glyphRange(forCharacterRange: title, actualCharacterRange: nil)
            let rect = view.layoutManager.boundingRect(forGlyphRange: glyphs, in: view.textContainer)
            let bottom = view.codeBlocks.bottom(of: title, in: view) ?? (rect.maxY + view.textContainerInset.top)
            height = max(height, ceil(bottom + bodyTitleGap) + 8)
        }
        return CGSize(width: width, height: height)
    }
}
#endif
