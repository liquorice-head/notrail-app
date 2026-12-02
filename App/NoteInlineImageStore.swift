import CryptoKit
import ImageIO
import NotesCore
import SwiftUI

/// Loads only assets already owned by this note; Markdown never supplies a path.
@Observable @MainActor final class NoteInlineImageStore {
    private(set) var images: [UUID: CGImage] = [:]
    private var generation = UUID()

    static func key(_ attachments: [Attachment], includingTrailingImages: Bool = false) -> Data {
        let images = imageAttachments(in: attachments, includingTrailingImages: includingTrailingImages)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(images)) ?? Data()
        return Data(SHA256.hash(data: data))
    }

    func reset() {
        generation = UUID()
        images = [:]
    }

    func load(_ attachments: [Attachment], disk: LibraryDisk, includingTrailingImages: Bool = false,
              imageLoader: (URL, Int) async -> CGImage? = { await NoteDrawingImage.load($0, maxSize: $1) }) async {
        // A cancelled SwiftUI task can enter after its replacement has started.
        // It must not invalidate that newer task's in-flight decode.
        guard !Task.isCancelled else { return }
        let token = UUID()
        generation = token
        var result: [UUID: CGImage] = [:]
        for attachment in Self.imageAttachments(in: attachments, includingTrailingImages: includingTrailingImages) {
            guard !Task.isCancelled, generation == token else { return }
            guard let original = await imageLoader(disk.attachmentURL(attachment), 1600) else { continue }
            guard !Task.isCancelled, generation == token else { return }
            if let drawing = attachment.markup, !drawing.marks.isEmpty,
               let png = try? NoteDrawingPNG.render(drawing, image: original),
               let source = CGImageSourceCreateWithData(png.data as CFData, nil),
               let combined = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                result[attachment.id] = combined
            } else {
                result[attachment.id] = original
            }
        }
        guard !Task.isCancelled, generation == token else { return }
        images = result
    }

    private static func imageAttachments(in attachments: [Attachment], includingTrailingImages: Bool) -> [Attachment] {
        attachments.filter { $0.isImage && (includingTrailingImages || $0.isInline == true) }
    }
}
