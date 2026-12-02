import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct NoteConnectionsPreview: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var selectedHeading = 0
    @State private var copied = false

    let noteID: UUID
    let onHeading: (String) -> Void
    let onInsert: (UUID) -> Void

    private var note: Note? { library.editableNote(noteID) }
    private var headings: [NoteHeadingSection] {
        guard let note else { return [] }
        return NoteHeadingFolding.sections(in: note.body, excludingBodyTitle: note.titleInBody == true)
    }
    private var suggestions: [Note] {
        library.snapshot.notes.filter { note in
            note.id != noteID && note.isActive && note.sealed == nil
                && (query.isEmpty || note.title.localizedCaseInsensitiveContains(query))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            Group {
                if sizeClass == .compact {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 30) {
                            outline
                            links
                        }
                        .padding(24)
                    }
                } else {
                    HStack(spacing: 0) {
                        ScrollView { outline.padding(24) }
                            .frame(width: 300)
                        Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1)
                        ScrollView { links.padding(24) }
                    }
                }
            }
            .navigationTitle("Links and Outline")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 760, minHeight: 560)
        #endif
    }

    private var outline: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Outline").font(.title2.weight(.semibold))
            Text(note?.displayTitle(in: locale) ?? "")
                .font(.subheadline).foregroundStyle(.secondary)
            if headings.isEmpty {
                Text("This note has no headings yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(headings.enumerated()), id: \.offset) { index, section in
                Button {
                    selectedHeading = index
                    onHeading(section.key)
                    dismiss()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "text.alignleft")
                            .foregroundStyle(.secondary)
                        Text(section.heading.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .padding(.leading, CGFloat(max(0, section.level - 1)) * 12)
                    .background(selectedHeading == index ? Color.accentColor.opacity(0.13) : .clear,
                                in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Link to This Note").font(.title2.weight(.semibold))
            Text("Opens this note even after you rename or move it.")
                .foregroundStyle(.secondary)
            Button(copied ? "Link Copied" : "Copy Link", systemImage: "link") {
                let address = NoteInternalLink.url(for: noteID).absoluteString
                #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(address, forType: .string)
                #else
                UIPasteboard.general.string = address
                #endif
                copied = true
            }
                .buttonStyle(.borderedProminent)
            Divider().padding(.vertical, 6)
            Text("Insert Link to Note").font(.title2.weight(.semibold))
            TextField("Note Title", text: $query)
                .textFieldStyle(.roundedBorder)
            ForEach(suggestions.prefix(5)) { suggestion in
                Button {
                    onInsert(suggestion.id)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "note.text")
                            .foregroundStyle(.secondary)
                        Text(suggestion.displayTitle(in: locale))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "plus")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
