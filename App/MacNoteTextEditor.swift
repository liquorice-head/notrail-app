#if os(macOS)
import AppKit
import NotesCore
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// A single native responder owns selection across every paragraph and list item.
struct MacNoteTextEditor: NSViewRepresentable {
    @Environment(\.noteInsertionColor) private var noteInsertionColor
    @Environment(\.appSurfacePalette) private var surfaces
    let markdown: String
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
    var excludesBodyTitle = true
    var hideCompletedChecklistItems = false
    var checklistRemindersEnabled = false
    var onChecklistReminder: (MarkdownBlock) -> Void = { _ in }
    var checklistAccent = NSColor.controlAccentColor
    var editingAccent = NSColor.controlAccentColor
    var bodyTitleGap: CGFloat = 0
    var onBodyTitleBottom: ((CGFloat?) -> Void)?
    var useSharedLinkCache = true
    var images: [UUID: CGImage] = [:]
    var hiddenImages: Set<UUID> = []
    var onOpenAttachment: (UUID) -> Void = { _ in }
    var makeAttachmentMenu: (UUID) -> NSMenu? = { _ in nil }
    var clipboardNoteID: UUID?
    var clipboardAttachments: [Attachment] = []
    var prepareClipboardPaste: ((String, Data?) -> String)?
    var onPasteAttachments: (() -> Bool)?

    final class TextView: NSTextView {
        static let markdownType = NSPasteboard.PasteboardType("com.liquorice.notrail.markdown-fragment")
        var focusChanged: ((Bool) -> Void)?
        var toggle: ((Int) -> Bool)?
        var toggleChecklist: ((Int) -> Void)?
        var openChecklistReminder: ((Int) -> Void)?
        var openAttachment: ((UUID) -> Void)?
        var nativeAttachmentMenu: ((UUID) -> NSMenu?)?
        var markdownSelection: (() -> String?)?
        var selectedSourceText: (() -> NSAttributedString?)?
        var attachmentClipboard: ((String) -> Data?)?
        var prepareClipboardPaste: ((String, Data?) -> String)?
        var pasteMarkdown: ((String) -> Bool)?
        var pasteRichText: ((NSAttributedString) -> Bool)?
        var pasteAttachments: (() -> Bool)?
        var finishComposition: (() -> Void)?
        var tableRows: [NoteTextTableLayout.Row] = []
        var tableWidth: CGFloat = -1
        var tableEditing: NoteTableEditing?
        let tableHosts = NoteTableHosts()
        let codeBlocks = NoteCodeBlockLayout()
        var quoteAnchors: [NoteQuoteLayout.Anchor] = []
        var headingButtons: [NSButton] = []
        var headingAnchors: [NoteLinkPresentation.HeadingAnchor] = []
        var checklistButtons: [(button: NSButton, range: NSRange, completed: Bool)] = []
        private var reminderControls: [(button: NSButton, caption: NSTextField?, prefix: NSRange, range: NSRange)] = []
        var bodyTitleRange: NSRange?
        var onBodyTitleBottom: ((CGFloat?) -> Void)?
        private var reportedBodyTitleBottom: CGFloat?
        var toggleHeading: ((Int) -> Void)?
        var prepareComposition: ((NSRange) -> NSRange)?
        var linkButtons: [NSButton] = []
        private var linkAnchors: [NoteLinkPresentation.Anchor] = []
        let inlineLinks = NoteInlineLinkLayout()
        var useSharedLinkCache = true

        var motionLayer: CALayer? {
            guard window != nil else { return nil }
            wantsLayer = true
            return layer
        }

        override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
            super.drawInsertionPoint(in: Self.textCaretRect(rect, in: self, at: selectedRange().location), color: color, turnedOn: flag)
        }

        override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
            let native = super.firstRect(forCharacterRange: range, actualRange: actualRange)
            return Self.screenCaretRect(native, in: self, range: range)
        }

        static func screenCaretRect(_ native: NSRect, in view: NSTextView, range: NSRange) -> NSRect {
            guard range.length == 0, native.height > 0, let window = view.window else { return native }
            let local = view.convert(window.convertFromScreen(native), from: nil)
            let adjusted = textCaretRect(local, in: view, at: range.location)
            return window.convertToScreen(view.convert(adjusted, to: nil))
        }

        /// Fixed-height table rows and image glyphs must not stretch the text cursor.
        static func textCaretRect(_ native: NSRect, in view: NSTextView, at location: Int) -> NSRect {
            guard let storage = view.textStorage, let layout = view.layoutManager else { return native }
            var rect = native
            let offset = min(max(0, location), storage.length)
            var index = offset
            if index > 0, index == storage.length || (storage.string as NSString).character(at: index) == 10 { index -= 1 }
            let attributes = index < storage.length ? storage.attributes(at: index, effectiveRange: nil) : view.typingAttributes
            let font = attributes[.font] as? NSFont ?? view.typingAttributes[.font] as? NSFont
                ?? view.font ?? NSFont.preferredFont(forTextStyle: .body)
            rect.size.height = min(rect.height, ceil(layout.defaultLineHeight(for: font)))
            let hasGlyph = offset < storage.length || (offset > 0 && (storage.string as NSString).character(at: offset - 1) != 10)
            if hasGlyph {
                let glyph = layout.glyphIndexForCharacter(at: min(offset, storage.length - 1))
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let baseline = line.minY + layout.location(forGlyphAt: glyph).y + view.textContainerOrigin.y
                rect.origin.y = max(rect.minY, baseline - font.ascender)
            }
            return rect
        }

        override func accessibilityChildren() -> [Any]? {
            (super.accessibilityChildren() ?? []) + linkButtons + headingButtons + codeBlocks.buttons + inlineLinks.views
                + checklistButtons.map(\.button) + reminderControls.map(\.button) + tableHosts.views
        }

        override func layout() {
            super.layout()
            guard let layoutManager, let textContainer else { return }
            let width = max(1, textContainer.containerSize.width)
            if let textStorage, abs(tableWidth - width) > 0.5 {
                tableWidth = width
                NoteTextTableLayout.configure(tableRows, storage: textStorage, width: width, interactive: tableEditing != nil)
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
            layoutManager.ensureLayout(for: textContainer)
            NoteTextTableLayout.hideNativeGlyphs(tableRows, layout: layoutManager)
            tableHosts.layout(tableRows, editing: tableEditing, in: self, width: width)
            codeBlocks.layout(in: self)
            inlineLinks.layout(in: self)
            let titleBottom: CGFloat?
            if let range = bodyTitleRange, range.location >= 0, NSMaxRange(range) <= string.utf16.count {
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                titleBottom = codeBlocks.bottom(of: range, in: self) ?? (rect.maxY + textContainerOrigin.y)
            } else { titleBottom = nil }
            if titleBottom != reportedBodyTitleBottom {
                reportedBodyTitleBottom = titleBottom
                let report = onBodyTitleBottom
                DispatchQueue.main.async { report?(titleBottom) }
            }
            for (button, anchor) in zip(headingButtons, headingAnchors) {
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: anchor.range.location, length: min(1, anchor.range.length)), actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                button.frame = NSRect(x: rect.minX + textContainerOrigin.x - 23, y: rect.minY + textContainerOrigin.y,
                                      width: 21, height: max(24, min(32, rect.height)))
            }
            for (button, anchor) in zip(linkButtons, linkAnchors) {
                let glyphs = layoutManager.glyphRange(forCharacterRange: anchor.slot, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                let frame = NSRect(x: rect.minX + textContainerOrigin.x, y: rect.minY + textContainerOrigin.y,
                                   width: 22, height: max(22, rect.height))
                if button.frame != frame { button.frame = frame }
            }
            for (button, range, _) in checklistButtons {
                if let frame = checklistFrame(for: range) { button.frame = frame }
            }
            for control in reminderControls {
                guard let mark = checklistFrame(for: control.prefix) else { continue }
                control.button.frame = CGRect(x: bounds.width - 30, y: mark.midY - 13, width: 26, height: 26)
                if let caption = control.caption {
                    let top = ChecklistReminderLayout.captionTop(for: control.range, layout: layoutManager,
                                                                 container: textContainer) + textContainerOrigin.y
                    caption.frame = CGRect(x: mark.minX + 24, y: top,
                                           width: max(0, bounds.width - mark.minX - 56), height: caption.fittingSize.height)
                }
            }
        }

        func checklistFrame(for range: NSRange) -> CGRect? {
            guard let layoutManager, let textContainer else { return nil }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            return CGRect(x: rect.minX + textContainerOrigin.x - 2,
                          y: rect.midY + textContainerOrigin.y - 11, width: 22, height: 22)
        }

        override func draw(_ dirtyRect: NSRect) {
            if let layoutManager, let textContainer {
                layoutManager.ensureLayout(for: textContainer)
                NoteTextTableLayout.hideNativeGlyphs(tableRows, layout: layoutManager)
            }
            codeBlocks.draw(in: self)
            super.draw(dirtyRect)
            guard let layoutManager, let textContainer else { return }
            NoteQuoteLayout.draw(quoteAnchors, layout: layoutManager, container: textContainer,
                                 origin: textContainerOrigin, dirty: dirtyRect)
            if tableEditing == nil {
                NoteTextTableLayout.draw(tableRows, layout: layoutManager, container: textContainer,
                                         origin: textContainerOrigin, width: max(1, textContainer.containerSize.width))
            }
        }

        func installHeadingButtons(_ anchors: [NoteLinkPresentation.HeadingAnchor]) {
            var available = Dictionary(uniqueKeysWithValues: zip(headingAnchors.map(\.key), headingButtons))
            headingAnchors = anchors
            headingButtons = anchors.map { anchor in
                let image = NSImage(systemSymbolName: anchor.collapsed ? "chevron.right" : "chevron.down",
                                    accessibilityDescription: nil)!
                let button = available.removeValue(forKey: anchor.key)
                    ?? NSButton(image: image, target: self, action: #selector(tappedHeading(_:)))
                button.image = image
                button.tag = anchor.row
                button.isBordered = false
                button.imageScaling = .scaleProportionallyDown
                button.contentTintColor = .secondaryLabelColor
                button.setAccessibilityLabel(AppLocalization.locale.localized(anchor.collapsed ? "Expand Section" : "Collapse Section") + " " + anchor.title)
                button.setAccessibilityValue(AppLocalization.locale.localized(anchor.collapsed ? "Collapsed" : "Expanded"))
                button.setAccessibilityIdentifier("heading-disclosure-\(anchor.row)")
                if button.superview !== self { addSubview(button) }
                return button
            }
            available.values.forEach { $0.removeFromSuperview() }
            needsLayout = true
        }
        @objc private func tappedHeading(_ sender: NSButton) { toggleHeading?(sender.tag) }

        func installChecklistButtons(_ document: MacNoteDocument, presentation: NoteLinkPresentation,
                                     display: NSMutableAttributedString, accent: NSColor) {
            var available = Dictionary(uniqueKeysWithValues: checklistButtons.map { ($0.button.tag, $0.button) })
            checklistButtons = document.parts.compactMap { part in
                guard case .checklist(let completed) = part.block.kind, presentation.isVisible(part.range) else { return nil }
                let button = available.removeValue(forKey: part.block.id)
                    ?? NSButton(title: "", target: self, action: #selector(tappedChecklist(_:)))
                button.tag = part.block.id
                if let layer = button.layer { NativeNoteMotion.resetCompletedButton(layer) }
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.image = NSImage(systemSymbolName: completed ? "checkmark.circle.fill" : "circle",
                                       accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
                button.setAccessibilityIdentifier("checklist-item-\(part.block.id)")
                button.setAccessibilityLabel(AppLocalization.locale.localized(completed ? "Mark as Incomplete" : "Mark as Complete"))
                button.setAccessibilityValue(String(part.text.characters))
                if button.superview !== self { addSubview(button) }
                let prefix = NSRange(location: part.range.location, length: part.content.location - part.range.location)
                let displayedPrefix = presentation.displayRange(prefix)
                display.addAttribute(.foregroundColor, value: NSColor.clear, range: displayedPrefix)
                return (button, displayedPrefix, completed)
            }
            available.values.forEach { $0.removeFromSuperview() }
            updateChecklistAccent(accent)
            needsLayout = true
        }

        func installChecklistReminderControls(_ document: MacNoteDocument, presentation: NoteLinkPresentation,
                                    display: NSMutableAttributedString, enabled: Bool, accent: NSColor) {
            for control in reminderControls {
                control.button.removeFromSuperview()
                control.caption?.removeFromSuperview()
            }
            reminderControls = []
            guard enabled else { return }
            reminderControls = document.parts.compactMap { part in
                guard case .checklist = part.block.kind, presentation.isVisible(part.range) else { return nil }
                let summary = ChecklistReminderLayout.summary(for: part.block)
                let range = presentation.displayRange(part.range)
                ChecklistReminderLayout.addSpace(in: display, at: range, captionHeight: summary == nil ? 0 : 17)
                let button = NSButton(title: "", target: self, action: #selector(tappedChecklistReminder(_:)))
                button.tag = part.block.id
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.image = NSImage(systemSymbolName: "info.circle",
                                       accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
                button.contentTintColor = .secondaryLabelColor
                button.setAccessibilityIdentifier("checklist-reminder-\(part.block.id)")
                button.setAccessibilityValue(summary)
                button.setAccessibilityLabel(AppLocalization.text("Reminder") + ", " + part.block.text)
                addSubview(button)
                let caption = summary.map { summary in
                    let label = NSTextField(labelWithString: "◷  " + summary)
                    label.font = .preferredFont(forTextStyle: .caption1)
                    label.textColor = accent
                    addSubview(label)
                    return label
                }
                let prefix = NSRange(location: part.range.location, length: part.content.location - part.range.location)
                return (button, caption, presentation.displayRange(prefix), range)
            }
            needsLayout = true
        }

        @objc private func tappedChecklistReminder(_ sender: NSButton) { openChecklistReminder?(sender.tag) }

        func reminderCaptionBottom(layout: NSLayoutManager, container: NSTextContainer) -> CGFloat? {
            guard let last = reminderControls.last(where: { $0.caption != nil }), let caption = last.caption else { return nil }
            return ChecklistReminderLayout.captionTop(for: last.range, layout: layout, container: container)
                + textContainerOrigin.y + caption.fittingSize.height
        }

        func updateChecklistAccent(_ accent: NSColor) {
            for (button, _, completed) in checklistButtons {
                button.contentTintColor = completed ? accent : .secondaryLabelColor
            }
            for control in reminderControls { control.caption?.textColor = accent }
        }

        @objc private func tappedChecklist(_ sender: NSButton) { toggleChecklist?(sender.tag) }

        func installLinkButtons(_ anchors: [NoteLinkPresentation.Anchor], bodyTitleGap: CGFloat) {
            inlineLinks.install(anchors, in: self, useSharedCache: useSharedLinkCache,
                                bodyTitleRange: bodyTitleRange, bodyTitleGap: bodyTitleGap)
            linkButtons.forEach { $0.removeFromSuperview() }
            linkAnchors = anchors
            linkButtons = anchors.enumerated().map { index, anchor in
                let button = NSButton(title: "", target: self, action: #selector(revealLink(_:)))
                button.tag = index
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleProportionallyDown
                button.contentTintColor = .secondaryLabelColor
                button.setAccessibilityValue(anchor.key.url.host ?? anchor.key.url.absoluteString)
                button.setAccessibilityIdentifier("toggle-link-preview")
                updateLinkButton(button, for: anchor)
                addSubview(button)
                return button
            }
            needsLayout = true
        }

        @objc private func revealLink(_ sender: NSButton) {
            guard linkAnchors.indices.contains(sender.tag) else { return }
            let anchor = linkAnchors[sender.tag]
            inlineLinks.toggle(anchor, in: self)
            updateLinkButton(sender, for: anchor)
        }

        private func updateLinkButton(_ button: NSButton, for anchor: NoteLinkPresentation.Anchor) {
            let expanded = inlineLinks.isExpanded(anchor)
            button.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
            button.setAccessibilityLabel(AppLocalization.locale.localized(expanded ? "Collapse preview" : "Expand preview"))
        }

        var settingMarkedText = false
        var insertingText = false
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { focusChanged?(true) }
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            // Commit actual marked input before switching to compact link display.
            if hasMarkedText() { unmarkText() }
            else { finishComposition?() }
            let accepted = super.resignFirstResponder()
            if accepted { focusChanged?(false) }
            return accepted
        }
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if event.clickCount == 1, let layoutManager, let textContainer, let textStorage,
               let attachment = NoteTextAttachment.hit(in: textStorage, layout: layoutManager, container: textContainer,
                    point: CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)) {
                if event.modifierFlags.contains(.control), let menu = nativeAttachmentMenu?(attachment.identifier) {
                    menu.popUp(positioning: nil, at: point, in: self)
                } else { openAttachment?(attachment.identifier) }
                return
            }
            let index = characterIndexForInsertion(at: point)
            if event.clickCount == 1, toggle?(index) == true { return }
            super.mouseDown(with: event)
        }
        override func rightMouseDown(with event: NSEvent) {
            if let menu = attachmentContextMenu(for: event) {
                // Present only attachment actions; NSTextView otherwise appends
                // text-specific services such as AutoFill to this menu.
                menu.popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
            } else { super.rightMouseDown(with: event) }
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            attachmentContextMenu(for: event) ?? super.menu(for: event)
        }
        private func attachmentContextMenu(for event: NSEvent) -> NSMenu? {
            let point = convert(event.locationInWindow, from: nil)
            if let layoutManager, let textContainer, let textStorage,
               let attachment = NoteTextAttachment.hit(in: textStorage, layout: layoutManager, container: textContainer,
                    point: CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)),
               let menu = nativeAttachmentMenu?(attachment.identifier) {
                return menu
            }
            return nil
        }
        override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            if menuItem.action == #selector(paste(_:)), isEditable, pasteAttachments != nil,
               NSPasteboard.general.types?.contains(where: {
                   $0 == .fileURL || UTType($0.rawValue)?.conforms(to: .image) == true
               }) == true { return true }
            return super.validateMenuItem(menuItem)
        }

        override func paste(_ sender: Any?) {
            if let fragment = NSPasteboard.general.string(forType: Self.markdownType) {
                let metadata = NSPasteboard.general.data(forType: .init(NoteClipboard.attachmentType))
                let prepared = prepareClipboardPaste?(fragment, metadata) ?? fragment
                if pasteMarkdown?(prepared) == true { return }
            }
            if pasteAttachments?() == true { return }
            if let data = NSPasteboard.general.data(forType: .rtf),
               let rich = NSAttributedString(rtf: data, documentAttributes: nil), pasteRichText?(rich) == true { return }
            pasteAsPlainText(sender)
        }
        override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
            if let source = selectedSourceText?(), source.length == 0 {
                pasteboard.clearContents()
                return pasteboard.setString("", forType: .string)
            }
            let written = super.writeSelection(to: pasteboard, types: types)
            var plainWritten = false
            if let source = selectedSourceText?() {
                pasteboard.addTypes([.string, .rtf], owner: nil)
                plainWritten = pasteboard.setString(source.string, forType: .string)
                if let data = try? source.data(from: NSRange(location: 0, length: source.length),
                                               documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                    pasteboard.setData(data, forType: .rtf)
                }
            } else if pasteboard.string(forType: .string) == nil {
                let plain = (string as NSString)
                let pieces = selectedRanges.map(\.rangeValue).filter { $0.location != NSNotFound && NSMaxRange($0) <= plain.length }
                    .map { plain.substring(with: $0) }
                if !pieces.isEmpty {
                    pasteboard.addTypes([.string], owner: nil)
                    plainWritten = pasteboard.setString(pieces.joined(separator: "\n"), forType: .string)
                }
            }
            if let fragment = markdownSelection?(), !fragment.isEmpty {
                pasteboard.addTypes([Self.markdownType], owner: nil)
                pasteboard.setString(fragment, forType: Self.markdownType)
                if let data = attachmentClipboard?(fragment) {
                    let type = NSPasteboard.PasteboardType(NoteClipboard.attachmentType)
                    pasteboard.addTypes([type], owner: nil)
                    pasteboard.setData(data, forType: type)
                }
            }
            let selected = selectedRange()
            if selected.length == 1, let storage = textStorage,
               let attachment = storage.attribute(.attachment, at: selected.location, effectiveRange: nil) as? NoteTextAttachment,
               attachment.isPicture, let tiff = attachment.image?.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
                pasteboard.addTypes([.png], owner: nil)
                pasteboard.setData(png, forType: .png)
                pasteboard.setString(attachment.caption, forType: .string)
            }
            return written || plainWritten
        }
        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            var prepared = replacementRange
            if !hasMarkedText() {
                let requested = replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange
                prepared = prepareComposition?(requested) ?? requested
            }
            settingMarkedText = true
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: prepared)
            settingMarkedText = false
        }
        override func insertText(_ string: Any, replacementRange: NSRange) {
            insertingText = true
            super.insertText(string, replacementRange: replacementRange)
            insertingText = false
            finishComposition?()
        }
        override func unmarkText() {
            super.unmarkText()
            if !insertingText { finishComposition?() }
        }
    }

    typealias LinkPresentation = NoteLinkPresentation

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: MacNoteTextEditor
        var document: MacNoteDocument
        let headingState: NoteHeadingState
        var updating = false
        var requestID: UUID?
        /// Selection before native IME input, in full source-document coordinates.
        var compositionSelection: NSRange?
        private struct ChecklistMotion {
            let toggle: MarkdownBlock.ChecklistToggle
            let oldFrame: CGRect
            let sourceRow: Int
            let completing: Bool
        }
        private var checklistMotion: ChecklistMotion?
        var lastSelection: NSRange?
        var linkPresentation: LinkPresentation?
        var isFocused = false
        var imageSignature: [UUID: ObjectIdentifier] = [:]
        var hiddenSignature: Set<UUID> = []
        var renderedPalette: AppSurfacePalette = .system
        var bodyTitleGapSignature: CGFloat = 0
        var hideCompletedChecklistItemsSignature = false

        init(_ owner: MacNoteTextEditor) {
            self.owner = owner
            headingState = NoteHeadingState(noteID: owner.clipboardNoteID)
            document = MacNoteDocument(owner.markdown, images: owner.images, hidden: owner.hiddenImages, excludingBodyTitle: owner.excludesBodyTitle)
        }

        func sourceRange(_ displayed: NSRange) -> NSRange {
            linkPresentation?.sourceRange(displayed) ?? displayed
        }

        func install(_ body: String, in view: NSTextView, selection: NSRange? = nil, revealSelection: Bool = false,
                     preparedPresentation: LinkPresentation? = nil) {
            updating = true
            defer { updating = false }
            let changedBody = !document.source.utf8.elementsEqual(body.utf8)
            let motion = changedBody ? checklistMotion.flatMap { motion in
                MarkdownFrontMatter.body(in: motion.toggle.body).utf8
                    .elementsEqual(MarkdownFrontMatter.body(in: body).utf8) ? motion : nil
            } : nil
            if changedBody { checklistMotion = nil }
            let selected = selection ?? sourceRange(view.selectedRange())
            if preparedPresentation == nil {
                let next = MacNoteDocument(body, images: owner.images, hidden: owner.hiddenImages, excludingBodyTitle: owner.excludesBodyTitle,
                                           reusing: document)
                if changedBody { headingState.reconcile(from: document, to: next) }
                document = next
                imageSignature = owner.images.mapValues { ObjectIdentifier($0) }
                hiddenSignature = owner.hiddenImages
                bodyTitleGapSignature = owner.bodyTitleGap
                hideCompletedChecklistItemsSignature = owner.hideCompletedChecklistItems
            }
            let hideCompleted = owner.hideCompletedChecklistItems && !isFocused
            var presentation = preparedPresentation ?? LinkPresentation(document,
                collapsedHeadings: headingState.collapsedRows(in: document), compactLinks: !isFocused,
                bodyTitleGap: owner.bodyTitleGap, hideCompletedChecklistItems: hideCompleted)
            if revealSelection {
                let rows = presentation.revealingRows(for: selected)
                if !rows.isEmpty {
                    headingState.reveal(rows: rows, in: document)
                    presentation = LinkPresentation(document, collapsedHeadings: headingState.collapsedRows(in: document), compactLinks: !isFocused, bodyTitleGap: owner.bodyTitleGap, hideCompletedChecklistItems: hideCompleted)
                }
            }
            linkPresentation = presentation
            if let motion, let view = view as? TextView, NativeNoteMotion.isEnabled,
               (motion.sourceRow != motion.toggle.destinationRow || hideCompleted), let layer = view.motionLayer {
                NativeNoteMotion.reflow(layer, scale: view.window?.backingScaleFactor ?? 1)
            }
            let display = NSMutableAttributedString(attributedString: presentation.attributed)
            display.applySemanticColors(owner.surfaces)
            renderedPalette = owner.surfaces
            (view as? TextView)?.installChecklistButtons(document, presentation: presentation, display: display,
                                                       accent: owner.checklistAccent)
            (view as? TextView)?.installChecklistReminderControls(document, presentation: presentation, display: display,
                enabled: owner.checklistRemindersEnabled, accent: owner.checklistAccent)
            view.textStorage?.setAttributedString(display)
            let displayed = presentation.displayRange(selected)
            let start = min(max(0, displayed.location), view.string.utf16.count)
            view.setSelectedRange(NSRange(location: start, length: min(displayed.length, view.string.utf16.count - start)))
            if let view = view as? TextView {
                view.onBodyTitleBottom = owner.onBodyTitleBottom
                view.bodyTitleRange = owner.bodyTitleGap > 0
                    ? presentation.bodyTitleRange : nil
                view.useSharedLinkCache = owner.useSharedLinkCache
                view.installHeadingButtons(presentation.headingAnchors)
                view.quoteAnchors = presentation.quoteAnchors
                view.codeBlocks.install(presentation.codeAnchors, in: view)
                view.tableEditing = owner.tableEditing
                view.tableRows = NoteTextTableLayout.rows(in: document, map: { presentation.displayRange($0) })
                    .filter { $0.range.length > 0 }
                if let storage = view.textStorage, let width = view.textContainer?.containerSize.width,
                   width.isFinite, width > 0 {
                    view.tableWidth = width
                    NoteTextTableLayout.configure(view.tableRows, storage: storage, width: width, interactive: view.tableEditing != nil)
                } else {
                    view.tableWidth = -1
                }
                view.installLinkButtons(presentation.anchors, bodyTitleGap: owner.bodyTitleGap)
            }
            view.typingAttributes = [.font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor]
            view.invalidateIntrinsicContentSize()
            if let motion, let view = view as? TextView, NativeNoteMotion.isEnabled,
               let layer = view.motionLayer, motion.completing {
                let destination = view.checklistButtons.first { $0.button.tag == motion.toggle.destinationRow }
                let frame = destination.flatMap { view.checklistFrame(for: $0.range) }
                if let button = destination?.button {
                    button.wantsLayer = true
                    if let layer = button.layer { NativeNoteMotion.revealCompletedButton(layer) }
                }
                NativeNoteMotion.checkmark(from: motion.oldFrame, to: frame, in: layer,
                                           accent: owner.checklistAccent.cgColor, ink: NSColor.windowBackgroundColor.cgColor)
            }
        }

        /// Reveal the affected sections before an operation can replace hidden content.
        /// The original input is consumed; a subsequent Delete acts on visible text.
        @discardableResult
        func reveal(_ range: NSRange, in view: NSTextView, selection: NSRange? = nil) -> Bool {
            guard let presentation = linkPresentation else { return false }
            let rows = presentation.revealingRows(for: range)
            guard !rows.isEmpty else { return false }
            let selected = selection ?? sourceRange(view.selectedRange())
            headingState.reveal(rows: rows, in: document)
            owner.onBoundary()
            install(document.source, in: view, selection: selected)
            reportSelection(view)
            return true
        }

        func prepareComposition(_ displayRange: NSRange, in view: TextView) -> NSRange {
            let selected = sourceRange(view.selectedRange())
            let affected = sourceRange(displayRange)
            _ = reveal(affected, in: view, selection: selected)
            compositionSelection = selected
            return linkPresentation?.displayRange(affected) ?? affected
        }

        func activateChecklist(_ part: MacNoteDocument.Part, in view: TextView) {
            let frame = NativeNoteMotion.isEnabled
                ? view.checklistButtons.first(where: { $0.button.tag == part.block.id })?.button.frame
                : nil
            guard let toggle = owner.onToggle(part.block) else { return }
            checklistMotion = frame.map {
                ChecklistMotion(toggle: toggle, oldFrame: $0, sourceRow: part.block.id,
                                completing: part.block.kind == .checklist(false))
            }
        }

        func toggleHeading(_ row: Int, in view: TextView) {
            let original = document.source
            let key = linkPresentation?.sections.first(where: { $0.row == row })?.key
            if view.hasMarkedText() { view.unmarkText() }
            commitComposition(in: view)
            let currentRow = original.utf8.elementsEqual(document.source.utf8) ? row : key.flatMap { key in
                NoteHeadingFolding.sections(in: document.source, excludingBodyTitle: document.excludesBodyTitle)
                    .first(where: { $0.key == key })?.heading.id
            } ?? row
            guard let part = document.parts.first(where: { $0.block.id == currentRow }) else { return }
            var selected = sourceRange(view.selectedRange())
            owner.onBoundary()
            let expanding = linkPresentation?.sections.first(where: { $0.row == currentRow })?.collapsed == true
            if NativeNoteMotion.isEnabled, let layer = view.motionLayer {
                NativeNoteMotion.reflow(layer, scale: view.window?.backingScaleFactor ?? 1)
            }
            let toggled = headingState.toggle(row: currentRow, in: document)
            let next = LinkPresentation(document, collapsedHeadings: headingState.collapsedRows(in: document), compactLinks: !isFocused,
                                        bodyTitleGap: owner.bodyTitleGap,
                                        hideCompletedChecklistItems: owner.hideCompletedChecklistItems && !isFocused)
            if next.intersectsHidden(selected) {
                selected = NSRange(location: NSMaxRange(part.content), length: 0)
            }
            install(document.source, in: view, selection: selected, preparedPresentation: next)
            if NativeNoteMotion.isEnabled,
               let button = view.headingButtons.first(where: { $0.tag == currentRow }) {
                button.wantsLayer = true
                if let layer = button.layer { NativeNoteMotion.disclose(layer, expanding: expanding) }
            }
            if isFocused { reportSelection(view) }
            if toggled { AppHaptics.play(.selection) }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !updating, let replacementString else { return false }
            if let view = textView as? TextView, view.settingMarkedText || view.hasMarkedText() || compositionSelection != nil {
                if compositionSelection == nil { compositionSelection = sourceRange(textView.selectedRange()) }
                return true
            }
            let affected = sourceRange(affectedCharRange)
            if reveal(affected, in: textView) { return false }
            if let part = document.part(at: affected.location), part.block.kind == .table,
               NSMaxRange(affected) <= NSMaxRange(part.range), affected != part.range {
                owner.onTable(part.block)
                return false
            }
            guard let edited = document.replacing(affected, with: replacementString,
                                                 typingEdit: owner.typingEdit, typingAttributes: owner.typingAttributes) else { return false }
            publish(edited.body, in: textView, before: sourceRange(textView.selectedRange()), after: NSRange(location: edited.caret, length: 0))
            return false
        }

        func publish(_ body: String, in view: NSTextView, before: NSRange, after: NSRange, typing: Bool = true) {
            let previous = document.source
            let (body, after) = owner.normalizeChecklistEdit?(body, after) ?? (body, after)
            install(body, in: view, selection: after, revealSelection: true)
            if let transaction = owner.onTransaction {
                let committed = transaction(previous, body, before, after, typing)
                if !document.source.utf8.elementsEqual(committed.utf8), !document.adoptFrontMatterSource(committed) {
                    install(committed, in: view, selection: after, revealSelection: true)
                }
            } else { owner.onChange(body) }
            reportSelection(view)
        }

        func commitComposition(in view: TextView) {
            guard !updating, let before = compositionSelection, !view.hasMarkedText(), !view.settingMarkedText, !view.insertingText else { return }
            compositionSelection = nil
            // Folds are display-only in both modes; compact URL slots are never edited.
            guard isFocused else { return }
            let baseline = linkPresentation?.attributed.string ?? document.attributed.string
            if view.string.utf8.elementsEqual(baseline.utf8) { return }
            let old = Array(baseline)
            let new = Array(view.string)
            var prefix = 0
            while prefix < min(old.count, new.count),
                  String(old[prefix]).utf8.elementsEqual(String(new[prefix]).utf8) { prefix += 1 }
            var suffix = 0
            while suffix < min(old.count, new.count) - prefix,
                  String(old[old.count - suffix - 1]).utf8.elementsEqual(String(new[new.count - suffix - 1]).utf8) { suffix += 1 }
            let start = String(old.prefix(prefix)).utf16.count
            let removed = String(old[prefix..<(old.count - suffix)]).utf16.count
            let inserted = String(new[prefix..<(new.count - suffix)])
            let affected = sourceRange(NSRange(location: start, length: removed))
            guard let edited = document.replacing(affected, with: inserted, typingEdit: owner.typingEdit,
                                                  typingAttributes: owner.typingAttributes) else { return }
            publish(edited.body, in: view, before: before, after: NSRange(location: edited.caret, length: 0))
        }

        func paste(_ fragment: String, in view: NSTextView) -> Bool {
            let selected = sourceRange(view.selectedRange())
            if reveal(selected, in: view) { return true }
            guard let edited = document.pastingMarkdown(fragment, in: selected) else { return false }
            publish(edited.body, in: view, before: selected, after: NSRange(location: edited.caret, length: 0), typing: false)
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard compositionSelection == nil, !textView.hasMarkedText() else { return false }
            let outdent = commandSelector == #selector(NSResponder.insertBacktab(_:))
            guard outdent || commandSelector == #selector(NSResponder.insertTab(_:)) else { return false }
            let selected = sourceRange(textView.selectedRange())
            if reveal(selected, in: textView) { return true }
            guard let edited = document.indenting(selected, outdent: outdent) else { return false }
            publish(edited.body, in: textView, before: selected, after: edited.range, typing: false)
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? TextView else { return }
            commitComposition(in: view)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, compositionSelection == nil, let view = notification.object as? NSTextView,
                  view.window?.firstResponder === view else { return }
            reportSelection(view, userInitiated: true)
        }

        func reportSelection(_ view: NSTextView, userInitiated: Bool = false) {
            let range = sourceRange(view.selectedRange())
            if userInitiated, lastSelection != range { owner.onBoundary() }
            lastSelection = range
            owner.onDocumentSelection(range)
            if let selected = document.selection(range) {
                owner.onSelection(selected.block, selected.text, selected.range)
            } else { owner.onSelection(nil, nil, range) }
        }

        func toggle(at displayIndex: Int, in view: TextView) -> Bool {
            let index = sourceRange(NSRange(location: displayIndex, length: 0)).location
            guard let part = document.part(at: index), linkPresentation?.isVisible(part.range) != false else { return false }
            if part.attachmentID != nil { return false }
            if part.block.kind == .table { owner.onTable(part.block); return true }
            guard case .checklist = part.block.kind, index < part.content.location else { return false }
            activateChecklist(part, in: view)
            return true
        }
    }

    func attachmentPaste(enabled: Bool, perform: @escaping () -> Bool) -> Self {
        var copy = self
        copy.onPasteAttachments = enabled ? perform : nil
        return copy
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

    func attachmentMenu(_ make: @escaping (UUID) -> NSMenu?) -> Self {
        var editor = self
        editor.makeAttachmentMenu = make
        return editor
    }

    func headingFolding(excludingBodyTitle: Bool) -> Self {
        var editor = self
        editor.excludesBodyTitle = excludingBodyTitle
        return editor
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

    func editingAccent(_ color: Color?) -> Self {
        var copy = self
        copy.editingAccent = color.map(NSColor.init) ?? .controlAccentColor
        return copy
    }

    func checklistAccent(_ color: Color?) -> Self {
        var copy = self
        copy.checklistAccent = color.map(NSColor.init) ?? .controlAccentColor
        return copy
    }

    func bodyTitleMetadata(gap: CGFloat, onTitleBottom: @escaping (CGFloat?) -> Void) -> Self {
        var editor = self
        editor.bodyTitleGap = max(0, gap)
        editor.onBodyTitleBottom = onTitleBottom
        return editor
    }

    func sharedLinkCache(_ enabled: Bool) -> Self {
        var editor = self
        editor.useSharedLinkCache = enabled
        return editor
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TextView {
        let view = TextView()
        view.delegate = context.coordinator
        view.codeBlocks.prepareCopy = { [weak view] in
            guard let view else { return }
            if view.hasMarkedText() { view.unmarkText() }
            else { view.finishComposition?() }
        }
        view.pasteAttachments = onPasteAttachments
        view.tableEditing = tableEditing
        if !view.tableRows.isEmpty { view.needsLayout = true }
        view.isEditable = true
        view.isSelectable = true
        view.linkTextAttributes = [:]
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = false // The note's existing history handles both editor modes.
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityIdentifier("note-document-editor")
        view.setAccessibilityLabel(AppLocalization.text("Note Text"))
        view.focusChanged = { [weak coordinator = context.coordinator, weak view] focused in
            guard let coordinator, let view else { return }
            coordinator.isFocused = focused
            coordinator.install(coordinator.document.source, in: view)
            coordinator.owner.onFocus(focused)
        }
        view.toggleHeading = { [weak coordinator = context.coordinator, weak view] row in
            guard let coordinator, let view else { return }
            coordinator.toggleHeading(row, in: view)
        }
        view.prepareComposition = { [weak coordinator = context.coordinator, weak view] range in
            guard let coordinator, let view else { return range }
            return coordinator.prepareComposition(range, in: view)
        }
        view.toggle = { [weak coordinator = context.coordinator, weak view] index in
            guard let coordinator, let view else { return false }
            return coordinator.toggle(at: index, in: view)
        }
        view.openChecklistReminder = { [weak coordinator = context.coordinator] row in
            guard let coordinator,
                  let part = coordinator.document.parts.first(where: { $0.block.id == row }) else { return }
            coordinator.owner.onChecklistReminder(part.block)
        }
        view.toggleChecklist = { [weak coordinator = context.coordinator, weak view] row in
            guard let coordinator, let view,
                  let part = coordinator.document.parts.first(where: { $0.block.id == row }) else { return }
            coordinator.activateChecklist(part, in: view)
        }
        view.openAttachment = { [weak coordinator = context.coordinator] id in coordinator?.owner.onOpenAttachment(id) }
        view.nativeAttachmentMenu = { [weak coordinator = context.coordinator] id in
            coordinator?.owner.makeAttachmentMenu(id)
        }
        view.attachmentClipboard = { [weak coordinator = context.coordinator] fragment in
            guard let owner = coordinator?.owner else { return nil }
            return NoteClipboard.encode(markdown: fragment, sourceNoteID: owner.clipboardNoteID, attachments: owner.clipboardAttachments)
        }
        view.prepareClipboardPaste = { [weak coordinator = context.coordinator] fragment, data in
            coordinator?.owner.prepareClipboardPaste?(fragment, data) ?? fragment
        }
        view.selectedSourceText = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return nil }
            let selected = coordinator.sourceRange(view.selectedRange())
            guard selected.location != NSNotFound,
                  NSMaxRange(selected) <= coordinator.document.attributed.length else { return nil }
            return coordinator.document.attributed.attributedSubstring(from: selected)
        }
        view.markdownSelection = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return nil }
            return coordinator.document.markdownFragment(in: coordinator.linkPresentation?.sourceRange(view.selectedRange()) ?? view.selectedRange())
        }
        view.pasteMarkdown = { [weak coordinator = context.coordinator, weak view] fragment in
            guard let coordinator, let view else { return false }
            return coordinator.paste(fragment, in: view)
        }
        view.pasteRichText = { [weak coordinator = context.coordinator, weak view] native in
            guard let coordinator, let view, let rich = MacNoteDocument.richText(native) else { return false }
            return coordinator.paste(NoteInlineText.markdown(rich), in: view)
        }
        view.finishComposition = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.commitComposition(in: view)
        }
        context.coordinator.install(markdown, in: view)
        return view
    }

    func updateNSView(_ view: TextView, context: Context) {
        view.insertionPointColor = noteInsertionColor.map(NSColor.init) ?? .textColor
        let coordinator = context.coordinator
        if coordinator.owner.checklistAccent != checklistAccent { view.updateChecklistAccent(checklistAccent) }
        let checklistRemindersChanged = coordinator.owner.checklistRemindersEnabled != checklistRemindersEnabled
        coordinator.owner = self
        view.pasteAttachments = onPasteAttachments
        view.tableEditing = tableEditing
        if !view.tableRows.isEmpty { view.needsLayout = true }
        view.onBodyTitleBottom = onBodyTitleBottom
        if !view.hasMarkedText(), coordinator.compositionSelection == nil {
            let proseNeedsRefresh = !coordinator.document.source.utf8.elementsEqual(markdown.utf8)
                && !coordinator.document.adoptFrontMatterSource(markdown)
            if proseNeedsRefresh || coordinator.document.excludesBodyTitle != excludesBodyTitle
                || coordinator.bodyTitleGapSignature != bodyTitleGap || view.useSharedLinkCache != useSharedLinkCache
                || coordinator.imageSignature != images.mapValues({ ObjectIdentifier($0) })
                || coordinator.hiddenSignature != hiddenImages
                || coordinator.hideCompletedChecklistItemsSignature != hideCompletedChecklistItems
                || checklistRemindersChanged || coordinator.renderedPalette != surfaces {
                coordinator.install(markdown, in: view)
            }
        }
        if let request, coordinator.requestID != request.id {
            coordinator.requestID = request.id
            // Keep other sections folded when restoring a source-document caret.
            if request.focus, !coordinator.isFocused {
                coordinator.isFocused = true
                coordinator.install(markdown, in: view)
            }
            let part = coordinator.document.parts.first { $0.block.id == request.row }
            let start = request.row == nil ? 0 : part?.content.location ?? coordinator.document.attributed.length
            let length = request.row == nil ? coordinator.document.attributed.length : part?.content.length ?? 0
            let offset = min(request.range.location, length)
            let sourceRange = NSRange(location: start + offset, length: min(request.range.length, length - offset))
            if request.focus { coordinator.reveal(sourceRange, in: view, selection: sourceRange) }
            let displayedRange = coordinator.linkPresentation?.displayRange(sourceRange) ?? sourceRange
            if request.destinationHighlight {
                let target = part?.content ?? coordinator.document.part(at: sourceRange.location)?.content ?? sourceRange
                let displayedTarget = coordinator.linkPresentation?.displayRange(target) ?? target
                DispatchQueue.main.async { [weak view, weak coordinator] in
                    guard let view, coordinator?.requestID == request.id, let layer = view.motionLayer,
                          let layout = view.layoutManager, let container = view.textContainer else { return }
                    let rects = NativeNoteMotion.noteRangeRects(displayedTarget, layout: layout, container: container,
                                                               origin: view.textContainerOrigin)
                    NativeNoteMotion.highlight(rects, in: layer, color: editingAccent.withAlphaComponent(0.28).cgColor)
                }
            }
            coordinator.updating = true
            view.setSelectedRange(displayedRange)
            coordinator.updating = false
            DispatchQueue.main.async { [weak view, weak coordinator] in
                guard let view, coordinator?.requestID == request.id else { return }
                if request.focus { view.window?.makeFirstResponder(view) }
                else if view.window?.firstResponder === view { view.window?.makeFirstResponder(nil) }
            }
        }
    }

    static func dismantleNSView(_ view: TextView, coordinator: Coordinator) {
        view.tableHosts.removeAll()
        view.unmarkText()
        coordinator.commitComposition(in: view)
        view.inlineLinks.install([], in: view, useSharedCache: false, bodyTitleRange: nil, bodyTitleGap: 0)
        view.delegate = nil
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TextView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? 600)
        nsView.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        if let storage = nsView.textStorage, abs(nsView.tableWidth - width) > 0.5 {
            nsView.tableWidth = width
            NoteTextTableLayout.configure(nsView.tableRows, storage: storage, width: width, interactive: nsView.tableEditing != nil)
            nsView.needsDisplay = true
        }
        if let storage = nsView.textStorage, NoteTextAttachment.fit(in: storage, width: width) {
            nsView.layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        }
        guard let layout = nsView.layoutManager, let container = nsView.textContainer else { return nil }
        layout.ensureLayout(for: container)
        var height = max(32, ceil(layout.usedRect(for: container).height) + 8)
        height = max(height, ceil(nsView.codeBlocks.requiredHeight(in: nsView)))
        if let bottom = nsView.reminderCaptionBottom(layout: layout, container: container) {
            height = max(height, ceil(bottom) + 8)
        }
        if let bottom = nsView.inlineLinks.bottom(in: nsView) {
            height = max(height, ceil(bottom) + 8)
        }
        if bodyTitleGap > 0, let title = nsView.bodyTitleRange {
            let glyphs = layout.glyphRange(forCharacterRange: title, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let bottom = nsView.codeBlocks.bottom(of: title, in: nsView) ?? (rect.maxY + nsView.textContainerOrigin.y)
            height = max(height, ceil(bottom + bodyTitleGap) + 8)
        }
        return CGSize(width: width, height: height)
    }
}
#endif
