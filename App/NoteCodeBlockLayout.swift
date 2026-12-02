import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
typealias NoteCodeButton = NSButton
typealias NoteCodeTextView = NSTextView
#else
import UIKit
typealias NoteCodeButton = UIButton
typealias NoteCodeTextView = UITextView
#endif

/// Decorations belong to the display projection, never the stored document.
@MainActor final class NoteCodeBlockLayout: NSObject {
    private(set) var anchors: [NoteLinkPresentation.CodeAnchor] = []
    private(set) var buttons: [NoteCodeButton] = []
    var prepareCopy: (() -> Void)?

    static func configure(_ ranges: [NSRange], in output: NSMutableAttributedString) {
        let source = output.string as NSString
        for range in ranges where range.length > 0 && NSMaxRange(range) <= output.length {
            var offset = range.location
            while offset < NSMaxRange(range) {
                let paragraph = NSIntersectionRange(source.paragraphRange(for: NSRange(location: offset, length: 0)), range)
                let style = (output.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                style.firstLineHeadIndent = 12
                style.headIndent = 12
                style.tailIndent = -48
                style.paragraphSpacingBefore = offset == range.location ? 12 : 0
                style.paragraphSpacing = NSMaxRange(paragraph) == NSMaxRange(range) ? 24 : 0
                output.addAttribute(.paragraphStyle, value: style, range: paragraph)
                offset = NSMaxRange(paragraph)
            }
        }
    }

    func install(_ next: [NoteLinkPresentation.CodeAnchor], in view: NoteCodeTextView) {
        var available = Dictionary(uniqueKeysWithValues: zip(anchors, buttons).map { ($0.0.row, $0.1) })
        anchors = next
        buttons = next.map { anchor in
            let button: NoteCodeButton
            if let existing = available.removeValue(forKey: anchor.row) { button = existing }
            else {
                #if os(macOS)
                button = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)!, target: self, action: #selector(copyCode(_:)))
                button.isBordered = false
                button.imageScaling = .scaleProportionallyDown
                button.contentTintColor = .secondaryLabelColor
                #else
                button = UIButton(type: .system)
                button.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
                button.setPreferredSymbolConfiguration(.init(pointSize: 16), forImageIn: .normal)
                button.tintColor = .secondaryLabel
                button.addTarget(self, action: #selector(copyCode(_:)), for: .touchUpInside)
                #endif
                view.addSubview(button)
            }
            button.tag = anchor.row
            let label = AppLocalization.locale.localized("Copy Code")
            #if os(macOS)
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.setAccessibilityIdentifier("copy-code-block-\(anchor.row)")
            #else
            button.accessibilityLabel = label
            button.accessibilityIdentifier = "copy-code-block-\(anchor.row)"
            #endif
            return button
        }
        available.values.forEach { $0.removeFromSuperview() }
        #if os(macOS)
        view.needsLayout = true
        view.needsDisplay = true
        #else
        view.setNeedsLayout()
        view.setNeedsDisplay()
        #endif
    }

    func rect(for anchor: NoteLinkPresentation.CodeAnchor, in view: NoteCodeTextView) -> CGRect {
        #if os(macOS)
        guard let layout = view.layoutManager, let container = view.textContainer else { return .zero }
        let origin = view.textContainerOrigin
        #else
        let layout = view.layoutManager, container = view.textContainer
        let origin = CGPoint(x: view.textContainerInset.left, y: view.textContainerInset.top)
        #endif
        let range = anchor.range
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= (layout.textStorage?.length ?? 0) else { return .zero }
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var bounds = CGRect.null
        var lineCount = 0
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            bounds = bounds.union(used)
            lineCount += 1
        }
        guard !bounds.isNull else { return .zero }
        #if os(macOS)
        // AppKit draws a single monospaced line above the surface's visual
        // midpoint. Multi-line blocks already have balanced vertical margins.
        let visualCenterOffset: CGFloat = lineCount == 1 ? 3.5 : 0
        #else
        let visualCenterOffset: CGFloat = 0
        #endif
        return CGRect(x: origin.x, y: origin.y + bounds.minY - 10 - visualCenterOffset,
                      width: max(1, container.size.width), height: max(44, bounds.height + 20))
    }

    func layout(in view: NoteCodeTextView) {
        for (anchor, button) in zip(anchors, buttons) {
            let box = rect(for: anchor, in: view)
            button.isHidden = box.isEmpty
            let frame = CGRect(x: box.maxX - 44, y: box.midY - 22, width: 44, height: 44)
            if button.frame != frame { button.frame = frame }
        }
    }

    func requiredHeight(in view: NoteCodeTextView) -> CGFloat {
        anchors.map { rect(for: $0, in: view).maxY + 4 }.max() ?? 0
    }

    func bottom(of range: NSRange, in view: NoteCodeTextView) -> CGFloat? {
        anchors.first { $0.range == range }.map { rect(for: $0, in: view).maxY }
    }

    func draw(in view: NoteCodeTextView) {
        for anchor in anchors {
            let box = rect(for: anchor, in: view)
            #if os(macOS)
            NSColor.labelColor.withAlphaComponent(0.045).setFill()
            NSBezierPath(roundedRect: box, xRadius: AppLayout.cornerRadius, yRadius: AppLayout.cornerRadius).fill()
            #else
            UIColor.label.withAlphaComponent(0.045).setFill()
            UIBezierPath(roundedRect: box, cornerRadius: AppLayout.cornerRadius).fill()
            #endif
        }
    }

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    @objc private func copyCode(_ sender: NoteCodeButton) {
        let row = sender.tag
        prepareCopy?()
        guard let anchor = anchors.first(where: { $0.row == row }) else { return }
        Self.copy(anchor.text)
        #if os(macOS)
        sender.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        sender.setAccessibilityLabel(AppLocalization.locale.localized("Code Copied"))
        #else
        sender.setImage(UIImage(systemName: "checkmark"), for: .normal)
        sender.accessibilityLabel = AppLocalization.locale.localized("Code Copied")
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak sender] in
            #if os(macOS)
            sender?.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            sender?.setAccessibilityLabel(AppLocalization.locale.localized("Copy Code"))
            #else
            sender?.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
            sender?.accessibilityLabel = AppLocalization.locale.localized("Copy Code")
            #endif
        }
    }
}

/// The alternate search renderer uses the same plain-code clipboard action.
struct NoteCodeCopyButton: View {
    let text: String
    let row: Int
    @State private var copied = false
    var body: some View {
        Button {
            NoteCodeBlockLayout.copy(text)
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 16)).frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .help("Copy Code")
        .accessibilityLabel(AppLocalization.locale.localized(copied ? "Code Copied" : "Copy Code"))
        .accessibilityIdentifier("copy-code-block-\(row)")
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.5)); copied = false } catch {}
        }
    }
}
