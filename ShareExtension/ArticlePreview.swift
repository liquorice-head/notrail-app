import ImageIO
import NotesCore
import SwiftUI

struct ArticlePreview: View {
    let article: CapturedArticle

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Label(article.sourceURL.host() ?? article.sourceURL.absoluteString, systemImage: "globe")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if article.unavailableImages > 0 {
                Text("Images unavailable: \(article.unavailableImages)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("share-article-unavailable-images")
            }
            ForEach(article.blocks.indices, id: \.self) { index in
                switch article.blocks[index] {
                case .markdown(let source):
                    markdown(source)
                case .image(let file, let alt, let caption):
                    if let file {
                        ArticlePreviewImage(url: file.url, alt: alt)
                    }
                    let description = caption.isEmpty && file == nil ? alt : caption
                    if !description.isEmpty {
                        Text(description).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .accessibilityIdentifier("share-article-preview")
    }

    private func markdown(_ source: String) -> some View {
        let blocks = MarkdownBlock.parse(source)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks) { block in
                switch block.kind {
                case .heading:
                    Text(inline(block.text)).font(.headline)
                case .bullet, .ordered, .checklist:
                    let line = block.raw.drop(while: \.isWhitespace)
                    let indent = min(36, CGFloat(block.raw.count - line.count) * 4)
                    let marker = block.kind == .ordered ? String(line.prefix { !$0.isWhitespace }) : "•"
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker).foregroundStyle(.secondary)
                        Text(inline(block.text))
                    }
                    .padding(.leading, indent)
                case .quote:
                    Text(inline(block.text)).foregroundStyle(.secondary).padding(.leading, 10)
                case .code:
                    Text(block.text).font(.system(.callout, design: .monospaced))
                case .divider:
                    Divider()
                case .table:
                    Text(MarkdownPlainText.document(block.raw))
                case .paragraph:
                    Text(inline(block.text)).font(.body)
                }
            }
        }
    }

    private func inline(_ source: String) -> AttributedString {
        (try? AttributedString(markdown: source,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)
    }
}

private struct ArticlePreviewImage: View {
    let url: URL
    let alt: String
    @State private var thumbnail: CGImage?

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(thumbnail, scale: 1, label: alt.isEmpty ? Text("Article Image") : Text(alt))
                    .resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            } else {
                Color.clear.frame(height: 1).accessibilityHidden(true)
            }
        }
        .task {
            thumbnail = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil as CGImage? }
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                               kCGImageSourceCreateThumbnailWithTransform: true,
                               kCGImageSourceThumbnailMaxPixelSize: 1000] as CFDictionary
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            }.value
        }
    }
}
