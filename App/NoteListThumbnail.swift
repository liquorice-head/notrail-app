import CryptoKit
import NotesCore
import QuickLookThumbnailing
import SwiftUI

struct NoteListThumbnail: View {
    @Environment(LibraryModel.self) private var library
    @State private var image: CGImage?
    let attachment: Attachment
    let revision: Int

    private var taskKey: Data {
        // Markup edits replace the preview even when the attachment ID is unchanged.
        NoteListThumbnailCache.contentKey(attachment)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppLayout.cornerRadius).fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: attachment.isImage ? .fill : .fit)
            } else {
                Image(systemName: attachment.isImage ? "photo" : attachment.isAudio ? "waveform" : "doc")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .accessibilityHidden(true)
        .task(id: taskKey + Data(String(revision).utf8)) {
            image = nil
            let loaded = await NoteListThumbnailCache.shared.load(attachment, disk: library.disk)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

@MainActor final class NoteListThumbnailCache {
    static let shared = NoteListThumbnailCache()
    private let images = NSCache<NSString, CGImage>()

    init() {
        images.totalCostLimit = 12 * 1024 * 1024
        images.countLimit = 200
    }

    static func contentKey(_ attachment: Attachment) -> Data {
        var content = attachment
        content.recognizedText = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: (try? encoder.encode(content)) ?? Data()))
    }

    func load(_ attachment: Attachment, disk: LibraryDisk) async -> CGImage? {
        let url = disk.attachmentURL(attachment)
        let metadata = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let version = Self.contentKey(attachment).base64EncodedString()
        let key = "\(url.path)|\(metadata?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(metadata?.fileSize ?? 0)|\(version)" as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard !Task.isCancelled else { return nil }

        let result: CGImage?
        if attachment.isImage {
            let original = await NoteDrawingImage.load(url, maxSize: 160)
            guard !Task.isCancelled else { return nil }
            if let original, let markup = attachment.markup, !markup.marks.isEmpty {
                // Render at thumbnail resolution instead of exporting a full-size PNG.
                let renderer = ImageRenderer(content:
                    NoteDrawingSurface(image: original, marks: markup.marks)
                        .frame(width: CGFloat(original.width), height: CGFloat(original.height)))
                renderer.scale = 1
                result = renderer.cgImage ?? original
            } else {
                result = original
            }
        } else if attachment.isAudio {
            result = nil
        } else {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 160, height: 160),
                                                      scale: 1, representationTypes: .thumbnail)
            result = await withCheckedContinuation { continuation in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                    continuation.resume(returning: representation?.cgImage)
                }
            }
        }
        guard !Task.isCancelled, let result else { return nil }
        images.setObject(result, forKey: key, cost: result.bytesPerRow * result.height)
        return result
    }
}
