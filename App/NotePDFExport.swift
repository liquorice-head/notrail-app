import ImageIO
import NotesCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor enum NotePDFExport {
    private static let pageSize = CGSize(width: 595.28, height: 841.89)
    private static let margin: CGFloat = 48
    private static let printable = CGSize(width: pageSize.width - 2 * margin, height: pageSize.height - 2 * margin)

    static func render(_ note: Note, title: String, disk: LibraryDisk) async throws -> Data {
        let images = NoteInlineImageStore()
        await images.load(note.attachments, disk: disk, includingTrailingImages: true)
        try Task.checkCancellation()
        let content = document(note, title: title, images: images.images)
        return try paginate(content, title: title)
    }

    private static func document(_ note: Note, title: String, images: [UUID: CGImage]) -> NSAttributedString {
        let source = note.body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let native = MacNoteDocument(source, images: images, excludingBodyTitle: false)
        let result = NSMutableAttributedString(string: "")
        let attachments = Dictionary(note.attachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var referenced = Set<UUID>()

        if note.titleInBody != true || native.bodyTitlePart == nil {
            result.append(NSAttributedString(string: title, attributes: [
                .font: NoteNativeFont(name: "Helvetica-Bold", size: 25) ?? .boldSystemFont(ofSize: 25),
                .foregroundColor: NoteNativeColor.black
            ]))
            result.append(NSAttributedString(string: "\n\n"))
        }

        for (index, part) in native.parts.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n")) }
            if let id = part.attachmentID {
                referenced.insert(id)
                if let image = images[id] {
                    result.append(illustration(image))
                } else {
                    let caption = NoteTextAttachment.caption(in: part.block.text)
                    result.append(attachmentLabel(attachments[id]?.name ?? caption))
                }
            } else {
                let text = native.attributed.attributedSubstring(from: part.range)
                result.append(part.block.kind == .table ? tableText(text) : text)
            }
        }

        for drawing in note.drawings ?? [] where !drawing.marks.isEmpty {
            guard let png = try? NoteDrawingPNG.render(drawing),
                  let source = CGImageSourceCreateWithData(png.data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            result.append(NSAttributedString(string: "\n\n"))
            result.append(illustration(image))
        }
        for attachment in note.attachments where attachment.isInline != true && !referenced.contains(attachment.id) {
            result.append(NSAttributedString(string: "\n\n"))
            result.append(images[attachment.id].map(illustration) ?? attachmentLabel(attachment.name))
        }

        normalizeForPrint(result)
        return result
    }

    private static func attachmentLabel(_ name: String) -> NSAttributedString {
        NSAttributedString(string: name.isEmpty ? String(localized: "Attachment") : name, attributes: [
            .font: NoteNativeFont(name: "Helvetica-Oblique", size: 12) ?? .systemFont(ofSize: 12),
            .foregroundColor: NoteNativeColor.darkGray
        ])
    }

    private static func illustration(_ image: CGImage) -> NSAttributedString {
        let ratio = CGFloat(image.width) / CGFloat(image.height)
        let width = min(printable.width, (printable.height - 24) * ratio)
        let size = CGSize(width: width, height: width / ratio)
        let attachment = NSTextAttachment()
        #if os(macOS)
        attachment.image = NSImage(cgImage: image, size: size)
        #else
        attachment.image = UIImage(cgImage: image)
        #endif
        attachment.bounds = CGRect(origin: .zero, size: size)
        return NSAttributedString(attachment: attachment)
    }

    private static func tableText(_ source: NSAttributedString) -> NSAttributedString {
        let table = NSMutableAttributedString(attributedString: source)
        let characters = table.string as NSString
        for index in (0..<characters.length).reversed() where characters.character(at: index) == 9 {
            // A visible separator keeps wide tables readable when rows wrap on paper.
            table.replaceCharacters(in: NSRange(location: index, length: 1), with: "  │  ")
        }
        return table
    }

    private static func normalizeForPrint(_ text: NSMutableAttributedString) {
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttributes(in: whole) { attributes, range, _ in
            let font = attributes[.font] as? NoteNativeFont ?? .systemFont(ofSize: 12)
            text.addAttribute(.font, value: printableFont(font), range: range)

            let color = attributes[.foregroundColor] as? NoteNativeColor
            if color == MacNoteDocument.linkColor {
                text.addAttribute(.foregroundColor, value: NoteNativeColor(red: 0.06, green: 0.28, blue: 0.60, alpha: 1), range: range)
            } else if color == nil || color == MacNoteDocument.textColor || color == MacNoteDocument.secondaryTextColor {
                text.addAttribute(.foregroundColor, value: NoteNativeColor.black, range: range)
            }

            if let style = attributes[.paragraphStyle] as? NSParagraphStyle,
               max(style.headIndent, style.firstLineHeadIndent) > printable.width / 3,
               let copy = style.mutableCopy() as? NSMutableParagraphStyle {
                // Keep deeply nested lists inside the page margins.
                copy.headIndent = min(style.headIndent, printable.width / 3)
                copy.firstLineHeadIndent = min(style.firstLineHeadIndent, printable.width / 3)
                text.addAttribute(.paragraphStyle, value: copy, range: range)
            }
        }
    }

    private static func printableFont(_ font: NoteNativeFont) -> NoteNativeFont {
        // System font subsets can map Cyrillic к to Latin ĸ when text is copied out of a PDF.
        guard font.fontName.hasPrefix(".") else { return font }
        let traits = font.fontDescriptor.symbolicTraits
        #if os(macOS)
        let bold = traits.contains(.bold)
        let italic = traits.contains(.italic)
        let mono = traits.contains(.monoSpace)
        #else
        let bold = traits.contains(.traitBold)
        let italic = traits.contains(.traitItalic)
        let mono = traits.contains(.traitMonoSpace)
        #endif
        let name = switch (mono, bold, italic) {
        case (true, true, true): "CourierNewPS-BoldItalicMT"
        case (true, true, false): "CourierNewPS-BoldMT"
        case (true, false, true): "CourierNewPS-ItalicMT"
        case (true, false, false): "CourierNewPSMT"
        case (false, true, true): "Helvetica-BoldOblique"
        case (false, true, false): "Helvetica-Bold"
        case (false, false, true): "Helvetica-Oblique"
        case (false, false, false): "Helvetica"
        }
        return NoteNativeFont(name: name, size: min(font.pointSize, printable.height / 3)) ?? font
    }

    private static func paginate(_ content: NSAttributedString, title: String) throws -> Data {
        let output = NSMutableData()
        var page = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &page, [kCGPDFContextTitle: title] as CFDictionary)
        else { throw CocoaError(.fileWriteUnknown) }

        let storage = NSTextStorage(attributedString: content)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        try writePages(content, layout: layout, in: context)
        return output as Data
    }

    private static func writePages(_ content: NSAttributedString, layout: NSLayoutManager, in context: CGContext) throws {
        defer { context.closePDF() }
        let count = layout.numberOfGlyphs
        var next = 0
        repeat {
            try Task.checkCancellation()
            let container = NSTextContainer(size: printable)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            let glyphs = layout.glyphRange(for: container)
            guard next == count || (glyphs.location == next && glyphs.length > 0) else {
                throw CocoaError(.fileWriteUnknown)
            }
            context.beginPDFPage(nil)
            drawPage(layout, glyphs: glyphs, in: context)
            addLinks(content, layout: layout, container: container, glyphs: glyphs, in: context)
            context.endPDFPage()
            next = NSMaxRange(glyphs)
        } while next < count
    }

    private static func drawPage(_ layout: NSLayoutManager, glyphs: NSRange, in context: CGContext) {
        context.saveGState()
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: pageSize))
        context.translateBy(x: margin, y: pageSize.height - margin)
        context.scaleBy(x: 1, y: -1)
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        #else
        UIGraphicsPushContext(context)
        #endif
        layout.drawBackground(forGlyphRange: glyphs, at: .zero)
        layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
        #if os(macOS)
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPopContext()
        #endif
        context.restoreGState()
    }

    private static func addLinks(_ content: NSAttributedString, layout: NSLayoutManager, container: NSTextContainer,
                                 glyphs: NSRange, in context: CGContext) {
        guard glyphs.length > 0 else { return }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        content.enumerateAttribute(.link, in: characters) { value, range, _ in
            guard let url = value as? URL, let scheme = url.scheme?.lowercased(),
                  ["https", "http", "mailto"].contains(scheme) else { return }
            let linkGlyphs = NSIntersectionRange(glyphs, layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil))
            guard linkGlyphs.length > 0 else { return }
            layout.enumerateEnclosingRects(forGlyphRange: linkGlyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                           in: container) { rect, _ in
                let pdfRect = CGRect(x: margin + rect.minX, y: pageSize.height - margin - rect.maxY,
                                     width: rect.width, height: rect.height)
                if !pdfRect.isEmpty { context.setURL(url as CFURL, for: pdfRect) }
            }
        }
    }
}
