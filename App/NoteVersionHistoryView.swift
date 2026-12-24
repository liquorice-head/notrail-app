import NotesCore
import SwiftUI

struct NoteVersionHistoryView: View {
    private enum Selection: Hashable {
        case current
        case version(UUID)
    }

    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale
    @State private var selected: Selection = .current
    @State private var path: [Selection] = []
    @State private var restored = false

    let noteID: UUID

    private var note: Note? { library.editableNote(noteID) }
    private var versions: [NoteVersion] {
        guard let note else { return [] }
        var entries = (note.versions ?? []).sorted {
            ($0.capturedAt, $0.id.uuidString) > ($1.capturedAt, $1.id.uuidString)
        }
        // The last close may have captured the exact text that is still current.
        if entries.first?.sameText(as: note) == true { entries.removeFirst() }
        return entries
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if note == nil {
                    ContentUnavailableView("Note Unavailable", systemImage: "note.text")
                } else if horizontalSizeClass == .compact {
                    ScrollView { versionList }
                } else {
                    HStack(spacing: 0) {
                        ScrollView { versionList }
                            .frame(width: 270)
                        Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1)
                        ScrollView { versionDetail(selected) }
                    }
                }
            }
            .navigationDestination(for: Selection.self) { selection in
                ScrollView { versionDetail(selection) }
                    .navigationTitle(rowTitle(selection))
            }
            .navigationTitle("Version History")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onChange(of: selected) { restored = false }
        .onChange(of: path) { restored = false }
        #if os(macOS)
        .frame(minWidth: 650, minHeight: 480)
        #endif
    }

    private var versionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(note?.displayTitle(in: locale) ?? "")
                .font(.title3.weight(.semibold))
                .padding(.bottom, 14)
            row(.current, date: note?.modified ?? .now, summary: "Latest edit")
            ForEach(versions) { version in
                let summary: LocalizedStringKey = version.fromOfflineConflict ? "Offline edit" : "Saved on close"
                row(.version(version.id), date: version.capturedAt, summary: summary)
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private func row(_ selection: Selection, date: Date, summary: LocalizedStringKey) -> some View {
        Group {
            if horizontalSizeClass == .compact {
                NavigationLink(value: selection) { rowLabel(selection, date: date, summary: summary) }
            } else {
                Button { selected = selection } label: { rowLabel(selection, date: date, summary: summary) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(selection == .current ? "version-current" : "version-snapshot")
    }

    private func rowLabel(_ selection: Selection, date: Date, summary: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: selection == .current ? "doc.text" : "clock.arrow.circlepath")
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(rowTitle(selection)).font(.headline)
                Text(dateLabel(date, style: selection == .current ? .medium : .none))
                    .font(.caption).foregroundStyle(.secondary)
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected == selection && horizontalSizeClass != .compact ? Color.accentColor.opacity(0.12) : .clear,
                    in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .contentShape(Rectangle())
    }

    private func rowTitle(_ selection: Selection) -> String {
        switch selection {
        case .current: return locale.localized("Current Version")
        case .version(let id):
            guard let version = versions.first(where: { $0.id == id }) else { return "" }
            if Calendar.current.isDateInToday(version.capturedAt) { return locale.localized("Today") }
            if Calendar.current.isDateInYesterday(version.capturedAt) { return locale.localized("Yesterday") }
            return version.capturedAt.formatted(.dateTime.locale(locale).day().month().year())
        }
    }

    @ViewBuilder
    private func versionDetail(_ selection: Selection) -> some View {
        if let note {
            let version = selectedVersion(selection)
            let date = version?.capturedAt ?? note.modified
            let changes = version.map { diff(from: $0, to: note) } ?? []
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    if horizontalSizeClass != .compact {
                        Text(rowTitle(selection)).font(.title2.weight(.semibold))
                    }
                    Text(dateLabel(date, style: .full))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Text("Differences from Current Version").font(.headline)
                VStack(alignment: .leading, spacing: 8) {
                    if selection == .current {
                        Text("This is the current version of the note").foregroundStyle(.secondary)
                    } else if changes.isEmpty {
                        Text("Text matches the current version").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                            Label(change.text, systemImage: change.added ? "plus.circle.fill" : "minus.circle.fill")
                                .foregroundStyle(change.added ? .green : .red)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                Text("Version Content").font(.headline)
                Text(version?.body ?? note.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .textSelection(.enabled)
                if case .version(let id) = selection {
                    Button("Restore as Separate Copy", systemImage: "doc.on.doc") {
                        restored = library.restoreVersion(of: noteID, versionID: id) != nil
                    }
                    .buttonStyle(.borderedProminent)
                    if restored {
                        Label("Copy Created", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("version-restored")
                    }
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }

    private func selectedVersion(_ selection: Selection) -> NoteVersion? {
        guard case .version(let id) = selection else { return nil }
        return versions.first { $0.id == id }
    }

    private func diff(from version: NoteVersion, to current: Note) -> [(added: Bool, text: String)] {
        let old = (version.title + "\n" + version.body).components(separatedBy: "\n")
        let new = (current.title + "\n" + current.body).components(separatedBy: "\n")
        return new.difference(from: old).compactMap { change in
            switch change {
            case .insert(_, let text, _): return (true, text)
            case .remove(_, let text, _): return (false, text)
            }
        }.filter { !$0.text.isEmpty }
    }

    private func dateLabel(_ date: Date, style: DateFormatter.Style) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = style
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
