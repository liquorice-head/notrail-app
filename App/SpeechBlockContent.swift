import NotesCore
import SwiftUI

struct SpeechBlockContent: View {
    let block: MarkdownBlock
    let textSize: CGFloat
    let ink: Color
    let images: [UUID: CGImage]
    let attachments: [Attachment]

    var body: some View {
        content
            .font(font)
            .lineSpacing(3)
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch block.kind {
        case .paragraph:
            let parts = paragraphParts
            if parts.count == 1, case .text(let source) = parts[0] {
                text(inline(source))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(parts.indices, id: \.self) { index in
                        switch parts[index] {
                        case .text(let source): text(inline(source))
                        case .illustration(let attachment):
                            SpeechIllustration(attachment: attachment, image: images[attachment.id])
                        }
                    }
                }
            }
        case .heading:
            text(inline(block.text))
                .accessibilityAddTraits(.isHeader)
        case .quote:
            text(inline(block.text.isEmpty ? " " : block.text))
                .padding(.leading, NoteQuoteLayout.textInset)
                .background(alignment: .leading) {
                    Rectangle().fill(.secondary)
                        .frame(width: NoteQuoteLayout.stripeWidth)
                        .padding(.leading, NoteQuoteLayout.stripeOffset)
                        .accessibilityHidden(true)
                }
        case .code:
            text(AttributedString(block.text))
        case .table:
            text(tableText)
        case .bullet:
            text(inline(block.text, prefix: NoteInlineText.listMarker(in: block.text) ?? "•"))
        case .ordered:
            let marker = block.raw.drop(while: \.isWhitespace).prefix { !$0.isWhitespace }
            text(inline(block.text, prefix: String(marker)))
        case .checklist(let done):
            text(inline(block.text, prefix: done ? "☑" : "☐"))
        case .divider:
            text(AttributedString("—"))
        }
    }

    private func text(_ content: AttributedString) -> some View {
        Text(content)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ source: String, prefix: String? = nil) -> AttributedString {
        var text = NoteInlineText.render(source)
        text.link = nil
        if let prefix { text.insert(AttributedString(prefix + "  "), at: text.startIndex) }
        return text
    }

    private var tableText: AttributedString {
        var output = AttributedString()
        for (rowIndex, cells) in block.tableRows.enumerated() {
            if rowIndex > 0 { output.append(AttributedString("\n")) }
            for (columnIndex, cell) in cells.enumerated() {
                if columnIndex > 0 { output.append(AttributedString(" · ")) }
                output.append(inline(cell))
            }
        }
        return output
    }

    private enum ParagraphPart {
        case text(String)
        case illustration(Attachment)
    }

    private var paragraphParts: [ParagraphPart] {
        var parts: [ParagraphPart] = []
        var pendingText: [String] = []
        // The Markdown parser can keep an attachment anchor and adjacent prose in one paragraph.
        for line in block.text.components(separatedBy: "\n") {
            guard let id = Self.illustrationID(in: line),
                  let attachment = attachments.first(where: { $0.id == id }) else {
                pendingText.append(line)
                continue
            }
            if !pendingText.isEmpty {
                parts.append(.text(pendingText.joined(separator: "\n")))
                pendingText.removeAll(keepingCapacity: true)
            }
            parts.append(.illustration(attachment))
        }
        if !pendingText.isEmpty { parts.append(.text(pendingText.joined(separator: "\n"))) }
        return parts
    }

    static func illustrationID(in line: String) -> UUID? {
        guard let separator = line.range(of: "]("), line[separator.upperBound...].range(of: "](") == nil else { return nil }
        return NoteAttachmentReference.id(in: line)
    }

    private var font: Font {
        switch block.kind {
        case .heading(let level): .system(size: textSize + (level == 1 ? 7 : 3), weight: .semibold)
        case .code: .system(size: textSize * 0.86, design: .monospaced)
        case .quote: .system(size: textSize).italic()
        default: .system(size: textSize)
        }
    }
}

struct SpeechIllustration: View {
    let attachment: Attachment
    let image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(image, scale: 1, label: Text(verbatim: attachment.name))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Label {
                    Text(verbatim: attachment.name)
                } icon: {
                    Image(systemName: "photo")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: AppLayout.cornerRadius))
            }
        }
        .accessibilityIdentifier("speech-illustration-\(attachment.id.uuidString)")
    }
}
