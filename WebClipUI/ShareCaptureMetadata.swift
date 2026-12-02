import NotesCore
import SwiftUI

struct ShareCaptureMetadata: View {
    struct Destination: Identifiable {
        let id: UUID
        let title: String
    }

    @Binding var tags: [String]
    @Binding var tagInput: String
    @Binding var folderID: UUID?
    let destinations: [Destination]
    let defaultFolderID: UUID?
    @FocusState private var tagsFocused: Bool

    private var defaultFolderTitle: String {
        destinations.first { $0.id == defaultFolderID }?.title ?? String(localized: "Inbox")
    }

    private var selectedFolderTitle: String {
        destinations.first { $0.id == folderID }?.title ?? defaultFolderTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Tags").font(.caption).foregroundStyle(.secondary)
                tagRow
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            }
            HStack {
                Label("Folder", systemImage: "folder")
                Spacer()
                Menu {
                    Picker("Folder", selection: $folderID) {
                        Text("Default Folder (\(defaultFolderTitle))").tag(nil as UUID?)
                        ForEach(destinations) { folder in
                            Text(folder.title).tag(Optional(folder.id))
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(selectedFolderTitle).lineLimit(1).truncationMode(.head)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.borderless)
                .padding(.horizontal, 11)
                .frame(minHeight: 32)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                #if os(iOS)
                // Recreate the native menu button when the selected path changes its width.
                .id(selectedFolderTitle)
                #endif
                .accessibilityIdentifier("share-folder-picker")
            }
            Divider()
        }
    }

    #if os(iOS)
    private struct ScrollEdges: Equatable {
        var leading = false
        var trailing = false
    }

    @State private var scrollEdges = ScrollEdges()
    #endif

    @ViewBuilder private var tagRow: some View {
        #if os(macOS)
        NoteTagWrapLayout { tagContents }
        #else
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 6) { tagContents }
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.never)
            .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
                ScrollEdges(leading: geometry.visibleRect.minX > 1,
                            trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
            } action: { _, edges in
                scrollEdges = edges
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [scrollEdges.leading ? .clear : .black, .black],
                                   startPoint: .leading, endPoint: .trailing).frame(width: 14)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, scrollEdges.trailing ? .clear : .black],
                                   startPoint: .leading, endPoint: .trailing).frame(width: 14)
                }
            }
            .onChange(of: tags.count) {
                if tagsFocused { reader.scrollTo("share-tags-input", anchor: .trailing) }
            }
        }
        #endif
    }

    @ViewBuilder private var tagContents: some View {
        ForEach(tags, id: \.self) { tag in
            Button {
                tags.removeAll { $0 == tag }
            } label: {
                HStack(spacing: 4) {
                    Text("#" + tag).lineLimit(1)
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(minHeight: 2 * AppLayout.cornerRadius)
                .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel("Remove tag \(tag)")
        }
        TextField("Add Tag", text: $tagInput)
            .textFieldStyle(.plain)
            .focused($tagsFocused)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .frame(width: 132)
            .frame(minHeight: 2 * AppLayout.cornerRadius)
            .onSubmit {
                tags = NoteTag.adding(tagInput, to: tags, catalog: [])
                tagInput = ""
            }
            .accessibilityIdentifier("share-tags-input")
            .id("share-tags-input")
    }
}
