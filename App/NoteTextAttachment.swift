import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One atomic character in the selectable document; the file stays in the library.
final class NoteTextAttachment: NSTextAttachment {
    let identifier: UUID
    let caption: String
    let imageRatio: CGFloat
    let isHidden: Bool
    let isPicture: Bool

    @MainActor init(id: UUID, caption: String, image: CGImage?, hidden: Bool) {
        identifier = id
        self.caption = caption
        isPicture = image != nil
        imageRatio = image.map { CGFloat($0.height) / max(1, CGFloat($0.width)) } ?? 0.18
        isHidden = hidden
        super.init(data: nil, ofType: nil)
        #if os(macOS)
        if let image { self.image = NSImage(cgImage: image, size: .zero) }
        else {
            self.image = NSImage(size: NSSize(width: 280, height: 44), flipped: false) { rect in
                NSColor.controlBackgroundColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: AppLayout.cornerRadius, yRadius: AppLayout.cornerRadius).fill()
                let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
                ("📎 " + caption).draw(in: NSRect(x: 10, y: 10, width: 260, height: 25),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
                return true
            }
        }
        #else
        if let image { self.image = UIImage(cgImage: image) }
        else {
            let traits = UITraitCollection.current
            let background = UIColor.secondarySystemBackground.resolvedColor(with: traits)
            let foreground = UIColor.label.resolvedColor(with: traits)
            self.image = UIGraphicsImageRenderer(size: CGSize(width: 280, height: 44)).image { _ in
                background.setFill()
                UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 280, height: 44), cornerRadius: AppLayout.cornerRadius).fill()
                let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
                ("📎 " + caption).draw(in: CGRect(x: 10, y: 10, width: 260, height: 25),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: foreground, .paragraphStyle: style])
            }
        }
        #endif
        fit(width: 420)
    }

    required init?(coder: NSCoder) {
        identifier = UUID(uuidString: coder.decodeObject(forKey: "notrailID") as? String ?? "") ?? UUID()
        caption = coder.decodeObject(forKey: "notrailCaption") as? String ?? ""
        imageRatio = CGFloat(coder.decodeDouble(forKey: "notrailRatio"))
        isHidden = coder.decodeBool(forKey: "notrailHidden")
        isPicture = coder.decodeBool(forKey: "notrailPicture")
        super.init(coder: coder)
    }
    override func encode(with coder: NSCoder) {
        super.encode(with: coder)
        coder.encode(identifier.uuidString, forKey: "notrailID")
        coder.encode(caption, forKey: "notrailCaption")
        coder.encode(Double(imageRatio), forKey: "notrailRatio")
        coder.encode(isHidden, forKey: "notrailHidden")
        coder.encode(isPicture, forKey: "notrailPicture")
    }
    @discardableResult func fit(width: CGFloat) -> Bool {
        let available = max(1, width - 2)
        let size = isHidden ? CGSize(width: 1, height: 1)
            : isPicture ? CGSize(width: available, height: max(24, available * imageRatio))
            : CGSize(width: min(280, available), height: 44)
        let next = CGRect(origin: .zero, size: size)
        guard bounds != next else { return false }
        bounds = next
        return true
    }
    @MainActor static func caption(in source: String) -> String {
        guard let start = source.firstIndex(of: "["), let end = source.range(of: "](", options: .backwards) else { return "" }
        return String(NoteInlineText.render(String(source[source.index(after: start)..<end.lowerBound])).characters)
    }

    /// Insertion-point APIs choose the position *after* an image on its right half.
    /// Use its actual glyph bounds so the whole visible attachment opens its actions.
    @MainActor static func hit(in text: NSAttributedString, layout: NSLayoutManager,
                               container: NSTextContainer, point: CGPoint) -> NoteTextAttachment? {
        layout.ensureLayout(for: container)
        guard layout.numberOfGlyphs > 0 else { return nil }
        let glyph = layout.glyphIndex(for: point, in: container)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point) else { return nil }
        let index = layout.characterIndexForGlyph(at: glyph)
        guard index < text.length, let attachment = text.attribute(.attachment, at: index, effectiveRange: nil) as? NoteTextAttachment,
              !attachment.isHidden else { return nil }
        return attachment
    }
    @discardableResult static func fit(in text: NSAttributedString, width: CGFloat) -> Bool {
        var changed = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let attachment = value as? NoteTextAttachment else { return }
            let paragraph = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let leading = max(0, max(paragraph?.firstLineHeadIndent ?? 0, paragraph?.headIndent ?? 0))
            let tail = paragraph?.tailIndent ?? 0
            let trailingBoundary = tail > 0 ? min(width, tail) : width + tail
            if attachment.fit(width: max(1, trailingBoundary - leading)) { changed = true }
        }
        return changed
    }
}
