import ImageIO
import LinkPresentation
import SwiftUI
import UniformTypeIdentifiers

/// The address stays a link; only the adjacent chevron reveals metadata.
struct NoteLinkPreview: View {
    let url: URL
    let useSharedCache: Bool
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                Link(destination: url) {
                    Text(verbatim: NoteLinkAddress.compact(url))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(.tint)
                .accessibilityIdentifier("note-link-address")
                .accessibilityLabel(url.absoluteString)
                NoteLinkDisclosure(url: url, isExpanded: $isExpanded)
            }
            .buttonStyle(.plain)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            if isExpanded {
                NoteLinkDetails(url: url, useSharedCache: useSharedCache)
            }
        }
    }
}

struct NoteLinkDisclosure: View {
    let url: URL
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isExpanded.toggle() }
        } label: {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel(isExpanded ? "Collapse preview" : "Expand preview")
        .accessibilityValue(url.host ?? url.absoluteString)
        .accessibilityIdentifier("toggle-link-preview")
    }
}

enum NoteLinkAddress {
    @MainActor static func compacting(_ text: AttributedString) -> AttributedString {
        var output = AttributedString()
        for run in text.runs {
            let label = String(text[run.range].characters)
            if let url = run.link, url.user == nil, url.password == nil,
               NoteInlineText.standaloneAddress(label) != nil {
                output.append(AttributedString(compact(url), attributes: run.attributes))
            } else {
                output.append(AttributedString(text[run.range]))
            }
        }
        return output
    }

    static func compact(_ url: URL) -> String {
        guard var host = url.host else { return url.absoluteString }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let port = url.port { host += ":\(port)" }
        let hasTail = !url.path.isEmpty && url.path != "/" || url.query != nil || url.fragment != nil
        return host + (hasTail ? "/…" : "")
    }
}

struct NoteLinkDetails: View {
    let url: URL
    let useSharedCache: Bool
    @State private var metadata: Metadata?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let thumbnail = metadata?.thumbnail, isImageAddress {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 144)
                    .clipShape(RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            }
            HStack(spacing: 10) {
                if let thumbnail = metadata?.thumbnail, !isImageAddress {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                }
                VStack(alignment: .leading, spacing: 5) {
                    if let title = metadata?.title {
                        Text(verbatim: title)
                            .font(.headline)
                            .lineLimit(3)
                    }
                    Text(verbatim: url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .frame(maxWidth: 460, alignment: .leading)
        .accessibilityIdentifier("link-preview-details")
        .task { await loadMetadata() }
    }

    private var isImageAddress: Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    private func loadMetadata() async {
        guard metadata == nil else { return }
        if useSharedCache, let cached = Self.cache.object(forKey: url as NSURL) {
            metadata = cached
            return
        }

        let provider = LPMetadataProvider()
        provider.timeout = 12
        let result = try? await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await provider.startFetchingMetadata(for: url)
        } onCancel: {
            provider.cancel()
        }
        guard let result, !Task.isCancelled else { return }

        let title = result.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = title?.isEmpty == false ? title : nil
        if let displayTitle { metadata = Metadata(title: displayTitle, thumbnail: nil) }

        var thumbnail = await Self.thumbnail(from: result.imageProvider)
        if thumbnail == nil, !Task.isCancelled { thumbnail = await Self.thumbnail(from: result.iconProvider) }
        guard !Task.isCancelled else { return }

        guard displayTitle != nil || thumbnail != nil else { return }
        let loaded = Metadata(title: displayTitle, thumbnail: thumbnail)
        if useSharedCache { Self.cache.setObject(loaded, forKey: url as NSURL) }
        metadata = loaded
    }

    private static func thumbnail(from provider: NSItemProvider?) async -> CGImage? {
        guard let provider, let type = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true
        }) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
                let thumbnail = source.flatMap {
                    CGImageSourceCreateThumbnailAtIndex($0, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 576,
                    ] as CFDictionary)
                }
                continuation.resume(returning: thumbnail)
            }
        }
    }

    private final class Metadata {
        let title: String?
        let thumbnail: CGImage?

        init(title: String?, thumbnail: CGImage?) {
            self.title = title
            self.thumbnail = thumbnail
        }
    }

    private static let cache: NSCache<NSURL, Metadata> = {
        let cache = NSCache<NSURL, Metadata>()
        cache.countLimit = 64
        return cache
    }()
}
