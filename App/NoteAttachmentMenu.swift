import NotesCore
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var attachmentOwnerID: UUID?
}

/// The note and its files are distinct targets even if there is only one file.
struct LinkedNoteActivityCommands: View {
    @Environment(LibraryModel.self) private var library
    let noteID: UUID

    var body: some View {
        if let note = library.record(noteID), note.isActive, note.sealed == nil {
            NoteActivityCommands(noteID: noteID)
            let files = note.attachments.filter {
                NoteActivityCommands.available(noteID: noteID, fileID: $0.id, library: library)
            }
            ForEach(files) { file in
                Menu {
                    NoteActivityCommands(noteID: noteID, fileID: file.id)
                } label: {
                    let matches = files.filter { $0.name == file.name }
                    if matches.count > 1, let index = matches.firstIndex(where: { $0.id == file.id }) {
                        Text(verbatim: "\(file.name) (\(index + 1))")
                    } else {
                        Text(verbatim: file.name)
                    }
                }
            }
        }
    }
}

struct NoteAttachmentFile: FileDocument {
    static let readableContentTypes: [UTType] = [.item]
    let data: Data

    init(url: URL) throws { data = try Data(contentsOf: url) }
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@Observable @MainActor final class NoteAttachmentExport {
    var file: NoteAttachmentFile?
    var type: UTType = .data
    var filename = ""
    var exporting = false
    var busy = false

    func prepare(_ attachment: Attachment, url: URL) async throws {
        if attachment.isImage, let markup = attachment.markup, !markup.marks.isEmpty {
            guard let image = await NoteDrawingImage.load(url, maxSize: 4096) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            file = NoteAttachmentFile(data: try NoteDrawingPNG.render(markup, image: image).data)
            type = .png
            filename = (attachment.name as NSString).deletingPathExtension + ".png"
        } else {
            file = try await Task.detached(priority: .userInitiated) {
                try NoteAttachmentFile(url: url)
            }.value
            type = UTType(attachment.type) ?? UTType(filenameExtension: (attachment.name as NSString).pathExtension) ?? .data
            filename = attachment.name
        }
    }
}

/// The same actions and grouping feed SwiftUI cards and native document attachments.
enum NoteAttachmentAction: String, Identifiable {
    case open, markup, copy, photos, save, addLive, removeLive, delete

    var id: Self { self }
    var accessibilityIdentifier: String {
        switch self {
        case .addLive: "file-add-live"
        case .removeLive: "file-remove-live"
        default: rawValue + "-note-attachment"
        }
    }
    var symbol: String {
        switch self {
        case .open: "arrow.up.right.square"
        case .markup: "pencil.tip"
        case .copy: "doc.on.doc"
        case .photos: "photo.badge.arrow.down"
        case .save: "square.and.arrow.down"
        case .addLive: "rectangle.badge.plus"
        case .removeLive: "rectangle.badge.minus"
        case .delete: "trash"
        }
    }
    func symbol(for attachment: Attachment) -> String {
        self == .open && attachment.isImage ? "photo" : symbol
    }
    func title(for attachment: Attachment) -> LocalizedStringResource {
        switch self {
        case .open: attachment.isImage ? "Open Original" : "Open"
        case .markup: "Markup"
        case .copy: "Copy Image"
        case .photos: "Save to Photos"
        case .save: attachment.isImage ? "Save Image…" : "Save File…"
        case .addLive: "Add Live Activity"
        case .removeLive: "Remove from Live Activity"
        case .delete: "Delete Attachment"
        }
    }
    @MainActor static func groups(for attachment: Attachment, noteID: UUID?, library: LibraryModel) -> [[Self]] {
        var actions: [[Self]] = attachment.isImage ? [[.copy, .photos, .save], [.open, .markup]] : [[.open, .save]]
        if let noteID, NoteActivityCommands.available(noteID: noteID, fileID: attachment.id, library: library) {
            actions.append([NoteActivityCommands.isActive(noteID: noteID, fileID: attachment.id) ? .removeLive : .addLive])
        }
        actions.append([.delete])
        return actions
    }
}

struct NoteAttachmentMenuActions: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.attachmentOwnerID) private var noteID
    let attachment: Attachment
    let perform: (NoteAttachmentAction) -> Void
    var body: some View {
        let groups = NoteAttachmentAction.groups(for: attachment, noteID: noteID, library: library)
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index]) { action in
                Button(role: action == .delete ? .destructive : nil) { perform(action) } label: {
                    Label { Text(action.title(for: attachment)) } icon: {
                        Image(systemName: action.symbol(for: attachment))
                    }
                }
                .accessibilityIdentifier(action.accessibilityIdentifier)
            }
        }
    }
}

#if os(macOS)
import AppKit

@MainActor enum NoteAttachmentNativeMenu {
    private final class Target: NSObject {
        let perform: () -> Void
        init(perform: @escaping () -> Void) { self.perform = perform }
        @objc func invoke(_ sender: NSMenuItem) { perform() }
    }

    static func make(attachment: Attachment, noteID: UUID, library: LibraryModel,
                     perform: @escaping (NoteAttachmentAction) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, group) in NoteAttachmentAction.groups(for: attachment, noteID: noteID, library: library).enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for action in group {
                let target = Target { perform(action) }
                let item = NSMenuItem(title: AppLocalization.text(action.title(for: attachment)),
                                      action: #selector(Target.invoke(_:)), keyEquivalent: "")
                item.target = target
                item.representedObject = target // NSMenuItem's target is weak.
                item.identifier = NSUserInterfaceItemIdentifier(action.accessibilityIdentifier)
                item.image = NSImage(systemSymbolName: action.symbol(for: attachment), accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        return menu
    }
}
#else
import UIKit

@MainActor enum NoteAttachmentNativeMenu {
    static func make(attachment: Attachment, noteID: UUID, library: LibraryModel,
                     perform: @escaping (NoteAttachmentAction) -> Void) -> UIMenu {
        UIMenu(children: NoteAttachmentAction.groups(for: attachment, noteID: noteID, library: library).map { group in
            UIMenu(options: .displayInline, children: group.map { action in
                UIAction(title: AppLocalization.text(action.title(for: attachment)),
                         image: UIImage(systemName: action.symbol(for: attachment)),
                         identifier: UIAction.Identifier(action.accessibilityIdentifier),
                         attributes: action == .delete ? .destructive : []) { _ in perform(action) }
            })
        })
    }
}
#endif
