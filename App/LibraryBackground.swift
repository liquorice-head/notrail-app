import ImageIO
import NotesCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension LibraryBackground.Style {
    var title: LocalizedStringKey {
        switch self {
        case .system: "Default"
        case .color: "Color"
        case .dots: "Dots"
        case .grid: "Grid"
        case .lines: "Lines"
        case .image: "Image"
        }
    }
}

extension LibraryBackground {
    var contentColorScheme: ColorScheme? {
        guard style != .system, style != .image, color.hasPrefix("#"),
              let rgb = Int(color.dropFirst(), radix: 16) else { return nil }
        let luminance = (Double(rgb >> 16) * 0.299 + Double((rgb >> 8) & 255) * 0.587 + Double(rgb & 255) * 0.114) / 255
        return luminance > 0.55 ? .light : .dark
    }
}

struct LibraryBackgroundSurface: View {
    @Environment(LibraryModel.self) private var library
    let background: LibraryBackground?
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(.windowBackground)
                if let background, background.style != .system {
                    if background.style == .image {
                        if let image {
                            if background.imageLayout == .tile {
                                Image(decorative: image, scale: max(0.1, Double(image.width) / (180 * background.imageScale)))
                                    .resizable(resizingMode: .tile)
                                    .opacity(0.35)
                            } else {
                                Image(decorative: image, scale: 1)
                                    .resizable().scaledToFill()
                                    .scaleEffect(max(1, background.imageScale))
                                    .opacity(0.35)
                            }
                        }
                    } else {
                        (Palette.color(background.color) ?? Color(.windowBackground))
                        pattern(background.style)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: background?.image?.id) {
            image = nil
            if let attachment = background?.image {
                let loaded = await NoteDrawingImage.load(library.disk.attachmentURL(attachment), maxSize: 2560)
                guard !Task.isCancelled else { return }
                image = loaded
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func pattern(_ style: LibraryBackground.Style) -> some View {
        Canvas { context, size in
            var path = Path()
            let step = 24.0
            if style == .dots {
                for x in stride(from: 12.0, to: size.width, by: step) {
                    for y in stride(from: 12.0, to: size.height, by: step) {
                        path.addEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
                    }
                }
                context.fill(path, with: .color(.primary.opacity(0.16)))
            } else if style == .grid || style == .lines {
                for y in stride(from: step, to: size.height, by: step) {
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                }
                if style == .grid {
                    for x in stride(from: step, to: size.width, by: step) {
                        path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                    }
                }
                context.stroke(path, with: .color(.primary.opacity(0.12)), lineWidth: 0.5)
            }
        }
    }
}

private extension Color {
    // Keep a native system background when personalization is reset.
    enum LibrarySystemColor { case windowBackground }
    init(_ value: LibrarySystemColor) {
        #if os(macOS)
        self.init(nsColor: .windowBackgroundColor)
        #else
        self.init(uiColor: .systemBackground)
        #endif
    }
}

struct PersonalizedBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var background: LibraryBackground?
    func body(content: Content) -> some View {
        content
            .background { LibraryBackgroundSurface(background: background).ignoresSafeArea() }
            .environment(\.colorScheme, background?.contentColorScheme ?? colorScheme)
    }
}

struct BackgroundSettingsLink: View {
    let title: LocalizedStringKey
    @Binding var background: LibraryBackground?
    var fallback: LibraryBackground?
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text((background?.style ?? .system).title).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) {
            BackgroundEditor(title: title, initial: background, fallback: fallback) { background = $0 }
        }
    }
}

struct BackgroundEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryModel.self) private var library
    @Environment(\.colorScheme) private var colorScheme
    let title: LocalizedStringKey
    let save: (LibraryBackground?) -> Void
    let fallback: LibraryBackground?
    @State private var draft: LibraryBackground
    @State private var photo: PhotosPickerItem?
    @State private var importing = false
    @State private var loading = false
    @State private var error: String?

    init(title: LocalizedStringKey, initial: LibraryBackground?, fallback: LibraryBackground? = nil,
         save: @escaping (LibraryBackground?) -> Void) {
        self.title = title
        self.save = save
        self.fallback = fallback
        _draft = State(initialValue: initial ?? LibraryBackground())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ZStack {
                        LibraryBackgroundSurface(background: draft.style == .system ? fallback : draft)
                        Text("Preview").font(.title3.weight(.medium))
                    }
                    .environment(\.colorScheme, (draft.style == .system ? fallback : draft)?.contentColorScheme ?? colorScheme)
                    .frame(height: 145)
                    .clipShape(.rect(cornerRadius: 12))
                    Picker("Background", selection: $draft.style) {
                        ForEach(LibraryBackground.Style.allCases, id: \.self) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .accessibilityIdentifier("background-style")
                    if draft.style != .system && draft.style != .image {
                        ColorPicker("Background Color", selection: Binding(
                            get: { Palette.color(draft.color) ?? .white },
                            set: { draft.color = Palette.hex($0) }
                        ), supportsOpacity: false)
                    }
                    if draft.style == .image {
                        #if os(iOS)
                        PhotosPicker(selection: $photo, matching: .images) {
                            Label("Choose Image", systemImage: "photo")
                        }
                        #else
                        Button("Choose Image", systemImage: "photo") { importing = true }
                        #endif
                        Picker("Placement", selection: $draft.imageLayout) {
                            Text("Fill").tag(LibraryBackground.ImageLayout.fill)
                            Text("Tile").tag(LibraryBackground.ImageLayout.tile)
                        }
                        VStack(alignment: .leading) {
                            Text("Scale")
                            Slider(value: $draft.imageScale, in: 1...3)
                        }
                        if loading { ProgressView() }
                    }
                } footer: {
                    Text("Backgrounds are saved in your library and sync through iCloud when sync is enabled. Default uses the shared appearance setting.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if draft.style != .image { draft.image = nil }
                        save(draft.style == .system ? nil : draft)
                        dismiss()
                    }
                    .disabled(loading || (draft.style == .image && draft.image == nil))
                    .accessibilityIdentifier("save-background")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                Task {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    await importImage { try Data(contentsOf: url) }
                }
            case .failure(let failure): error = AppLocalization.message(for: failure)
            }
        }
        .task(id: photo) {
            guard let photo else { return }
            await importImage { try await photo.loadTransferable(type: Data.self) ?? Data() }
        }
        #if os(macOS)
        .frame(width: 470, height: 560)
        #endif
    }

    @MainActor private func importImage(_ load: () async throws -> Data) async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let source = try await load()
            let data = try await Task.detached(priority: .userInitiated) {
                guard let imageSource = CGImageSourceCreateWithData(source as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 2560
                      ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
                let output = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                return output as Data
            }.value
            try Task.checkCancellation()
            let attachment = Attachment(name: "background.jpg", type: UTType.jpeg.identifier)
            try library.disk.saveAttachment(data, as: attachment)
            draft.image = attachment
        } catch is CancellationError {
        } catch { self.error = AppLocalization.message(for: error) }
    }
}
