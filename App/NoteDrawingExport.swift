import ImageIO
import NotesCore
import Photos
import SwiftUI
import UniformTypeIdentifiers

struct NoteDrawingPNG: FileDocument {
    static let readableContentTypes: [UTType] = [.png]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    @MainActor static func render(_ drawing: NoteDrawing, image: CGImage? = nil) throws -> Self {
        guard image != nil || !drawing.marks.isEmpty else { throw NoteDrawingExport.Failure.render }
        let ratio = image.map { Double($0.width) / Double($0.height) }
            ?? drawing.aspectRatio.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
        let size = CGSize(width: max(1, 2048 * min(1, ratio)),
                          height: max(1, 2048 / max(1, ratio)))
        let renderer = ImageRenderer(content:
            NoteDrawingSurface(image: image, marks: drawing.marks, isInline: image == nil)
                .background(.white)
                .environment(\.colorScheme, .light)
                .frame(width: size.width, height: size.height)
        )
        renderer.scale = 1
        renderer.isOpaque = true
        guard let image = renderer.cgImage else { throw NoteDrawingExport.Failure.render }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw NoteDrawingExport.Failure.render
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw NoteDrawingExport.Failure.render }
        return Self(data: data as Data)
    }
}

@Observable @MainActor
final class NoteDrawingExport {
    enum Failure: LocalizedError {
        case render, clipboard, photoPermission

        var errorDescription: String? {
            switch self {
            case .render: "Could not create an image of the sketch."
            case .clipboard: "Could not copy the image."
            case .photoPermission: "Allow Notrail to add images to Photos in your device settings."
            }
        }
    }

    struct Notice: Identifiable {
        let id = UUID()
        let message: String
        var isError = true
    }

    var file: NoteDrawingPNG?
    var exporting = false
    var isSavingPhotos = false
    var notice: Notice?

    func copy(_ drawing: NoteDrawing, image: CGImage? = nil) {
        do {
            let png = try NoteDrawingPNG.render(drawing, image: image)
            #if os(macOS)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setData(png.data, forType: .png) else { throw Failure.clipboard }
            #else
            UIPasteboard.general.setData(png.data, forPasteboardType: UTType.png.identifier)
            #endif
            AppHaptics.play(.success)
        } catch { report(error) }
    }

    func saveFile(_ drawing: NoteDrawing, image: CGImage? = nil) {
        do {
            file = try NoteDrawingPNG.render(drawing, image: image)
            exporting = true
        } catch { report(error) }
    }

    func savePhotos(_ drawing: NoteDrawing, image: CGImage? = nil) async {
        guard !isSavingPhotos else { return }
        isSavingPhotos = true
        defer { isSavingPhotos = false }
        do {
            // Capture the image before awaiting permission, so edits cannot change this export.
            let png = try NoteDrawingPNG.render(drawing, image: image)
            let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard permission == .authorized || permission == .limited else { throw Failure.photoPermission }
            try await PHPhotoLibrary.shared().performChanges { @Sendable [data = png.data] in
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }
            AppHaptics.play(.success)
            notice = Notice(message: AppLocalization.text("Image saved to Photos."), isError: false)
        } catch { report(error) }
    }

    func report(_ error: any Error) {
        notice = Notice(message: AppLocalization.message(for: error))
        AppHaptics.play(.error)
    }
}

struct NoteDrawingExportActions: View {
    let drawing: NoteDrawing
    let exporter: NoteDrawingExport
    var image: CGImage?
    var isImage = false
    var onChoose: () -> Void = {}

    private var canExport: Bool { isImage ? image != nil : !drawing.marks.isEmpty }

    var body: some View {
        Button("Copy Image", systemImage: "doc.on.doc") {
            onChoose()
            exporter.copy(drawing, image: image)
        }
            .accessibilityIdentifier("copy-drawing-image")
            .disabled(!canExport)
        Button("Save to Photos", systemImage: "photo.badge.arrow.down") {
            onChoose()
            Task { await exporter.savePhotos(drawing, image: image) }
        }
        .accessibilityIdentifier("save-drawing-photos")
        .disabled(!canExport || exporter.isSavingPhotos)
        Button("Save Image…", systemImage: "square.and.arrow.down") {
            onChoose()
            exporter.saveFile(drawing, image: image)
        }
            .accessibilityIdentifier("export-drawing-image")
            .disabled(!canExport)
    }
}
