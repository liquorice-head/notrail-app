import NotesCore
import SwiftUI

struct TripNotePicker: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var search = ""
    @State private var selectedFolder: UUID?
    @State private var expandedFolders: Set<UUID> = []
    @State private var showsCompactFolders = true

    let excluding: Set<UUID>
    let select: (Note) -> Void

    private struct FolderRow: Identifiable {
        let folder: Folder
        let depth: Int
        let hasChildren: Bool
        var id: UUID { folder.id }
    }

    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var folderRows: [FolderRow] {
        let folders = library.snapshot.folders.filter { !$0.isDeleted && !$0.isTrips }
        let groups = Dictionary(grouping: folders, by: \.parentID)
        func rows(under parent: UUID?, depth: Int) -> [FolderRow] {
            (groups[parent] ?? []).sorted(by: Folder.orderedBefore).flatMap { folder in
                let row = FolderRow(folder: folder, depth: depth, hasChildren: groups[folder.id] != nil)
                guard expandedFolders.contains(folder.id) else { return [row] }
                return [row] + rows(under: folder.id, depth: depth + 1)
            }
        }
        return rows(under: nil, depth: 0)
    }

    private var notes: [Note] {
        let query = term
        return library.snapshot.activeNotes.filter { note in
            guard note.sealed == nil, note.board == nil, note.trip == nil, !excluding.contains(note.id) else { return false }
            if !query.isEmpty { return library.matchesSearch(note, query: query) }
            return selectedFolder == nil || note.folderID == selectedFolder
        }
        .sorted { lhs, rhs in
            let order = lhs.displayTitle(in: locale).compare(rhs.displayTitle(in: locale),
                options: [.caseInsensitive, .numeric, .widthInsensitive], locale: locale)
            if order != .orderedSame { return order == .orderedAscending }
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField.padding(.horizontal, 16).padding(.vertical, 8)
                Divider()
                GeometryReader { geometry in
                    if geometry.size.width >= 560, term.isEmpty {
                        HStack(spacing: 0) {
                            List { folders(compact: false) }
                                .listStyle(.plain)
                                .frame(width: 218)
                            Divider()
                            noteList(showsFolders: false)
                        }
                    } else {
                        noteList(showsFolders: term.isEmpty)
                    }
                }
            }
            .navigationTitle("Link to Note")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(width: 640, height: 485)
        #else
        .frame(idealWidth: 640, idealHeight: 485)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-note-picker")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search Notes", text: $search)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("trip-note-search")
            if !search.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 38)
        .background(.quaternary, in: .rect(cornerRadius: AppLayout.cornerRadius))
    }

    private func noteList(showsFolders: Bool) -> some View {
        let results = notes
        return List {
            if showsFolders {
                DisclosureGroup(isExpanded: $showsCompactFolders) {
                    folders(compact: true)
                } label: {
                    HStack {
                        Text("Folders")
                        if !showsCompactFolders,
                           let folder = library.snapshot.folders.first(where: { $0.id == selectedFolder }) {
                            Spacer()
                            Text(folder.displayName(in: locale))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            if results.isEmpty {
                Label("No Results", systemImage: "doc.text.magnifyingglass")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(results) { note in noteRow(note) }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private func folders(compact: Bool) -> some View {
        folderButton(nil, compact: compact)
            .padding(.leading, 28)
            .accessibilityIdentifier("trip-note-all-folders")
        ForEach(folderRows) { row in
            HStack(spacing: 0) {
                if row.hasChildren {
                    let isExpanded = expandedFolders.contains(row.id)
                    Button {
                        if isExpanded { expandedFolders.remove(row.id) }
                        else { expandedFolders.insert(row.id) }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 38)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(row.folder.displayName(in: locale)))
                    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("trip-note-folder-disclosure-\(row.id.uuidString)")
                } else {
                    Color.clear.frame(width: 28, height: 1).accessibilityHidden(true)
                }
                folderButton(row.folder, compact: compact)
                    .accessibilityIdentifier("trip-note-folder-\(row.id.uuidString)")
            }
            .padding(.leading, CGFloat(min(row.depth, 5)) * 10)
        }
    }

    private func folderButton(_ folder: Folder?, compact: Bool) -> some View {
        let isSelected = selectedFolder == folder?.id
        return Button {
            selectedFolder = folder?.id
            if compact { showsCompactFolders = false }
        } label: {
            HStack(spacing: 8) {
                if let folder {
                    FolderSymbol(icon: folder.icon, tint: folder.tint)
                    Text(folder.displayName(in: locale)).lineLimit(1)
                } else {
                    Label("All Notes", systemImage: "tray.full")
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 38)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func noteRow(_ note: Note) -> some View {
        Button {
            select(note)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "note.text").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.displayTitle(in: locale)).lineLimit(2)
                    if (selectedFolder == nil || !term.isEmpty), let id = note.folderID {
                        let path = library.snapshot.folderPath(to: id).map { $0.displayName(in: locale) }
                        if !path.isEmpty {
                            Text(path.joined(separator: " / "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 38)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("trip-note-choice-\(note.id.uuidString)")
    }
}
