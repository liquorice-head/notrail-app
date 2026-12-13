#if os(macOS)
import NotesCore
import SwiftUI

struct AppleNotesImportPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryModel.self) private var library
    @Environment(\.locale) private var locale
    @State private var items: [AppleNotesItem] = []
    @State private var selected = Set<String>()
    @State private var query = ""
    @State private var busy = true
    @State private var error: String?
    @State private var workflowShown = false
    @State private var showReport = false
    @State private var prepared: AppleNotesPrepared?
    @State private var report: AppleNotesImportReport?
    @State private var working = false

    private var visible: [AppleNotesItem] {
        query.isEmpty ? items : items.filter {
            $0.title.localizedStandardContains(query) || $0.folderName.localizedStandardContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose notes to import. Their contents are read only after you select them.")
                    .foregroundStyle(.secondary)
                TextField("Search title or folder", text: $query)
                    .textFieldStyle(.roundedBorder)
                if busy { ProgressView("Loading Apple Notes list…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let error {
                    ContentUnavailableView("Could Not Open Apple Notes", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    List(visible) { item in
                        Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { checked in
                            if checked { selected.insert(item.id) } else { selected.remove(item.id) }
                        })) {
                            HStack(spacing: 10) {
                                Image(systemName: "note.text").foregroundStyle(.tint)
                                VStack(alignment: .leading) {
                                    Text(item.title).lineLimit(1)
                                    let attachments = locale.localized("\(item.attachmentCount) attachment")
                                    Text(verbatim: "\(item.folderName) · \(attachments)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if item.locked { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                            }
                        }
                        .disabled(item.locked)
                    }
                    Text("Selected: \(selected.count) of \(items.count)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .navigationTitle("Import from Apple Notes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Preview") { openPreview() }
                        .disabled(selected.isEmpty || busy || working)
                }
            }
        }
        .frame(width: 650, height: 540)
        .overlay { if working { ProgressView().padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius)) } }
        .sheet(isPresented: $workflowShown) {
            NavigationStack {
                Group { if showReport { reportBody } else { selectionPreviewBody } }
                    .navigationTitle(showReport ? "Import Report" : "Before Importing")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { workflowShown = false } } }
            }
            .frame(width: 580, height: 410)
        }
        .task { await load() }
    }

    private var selectionPreviewBody: some View {
        ScrollView { VStack(alignment: .leading, spacing: 18) {
            Text("Review the selected notes and attachments before importing.")
                .foregroundStyle(.secondary)
            ForEach(prepared?.contents ?? [], id: \.item.id) { content in
                VStack(alignment: .leading, spacing: 10) {
                    Label(content.item.title, systemImage: "note.text").font(.headline)
                    Text(content.item.folderName).font(.caption).foregroundStyle(.secondary)
                    Text(String(content.body.prefix(200))).lineLimit(4)
                    if !content.attachments.isEmpty {
                        Label(content.attachments.map(\.name).joined(separator: " · "), systemImage: "paperclip")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            }
            ForEach(prepared?.errors ?? []) { entry in
                Label("\(entry.title): \(entry.detail)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Button("Import Selected") { runImport() }
                .buttonStyle(.borderedProminent)
                .disabled(prepared?.contents.isEmpty != false || working)
            Spacer()
        }
        .padding(20) }
    }

    private var reportBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Import Complete", systemImage: "checkmark.circle.fill")
                .font(.title2.weight(.semibold)).foregroundStyle(.green)
            HStack(spacing: 10) {
                reportCount(report?.imported ?? 0, "Notes", symbol: "note.text")
                reportCount(report?.attachments ?? 0, "Attachments", symbol: "paperclip")
                reportCount(report?.errors ?? 0, "Errors", symbol: "exclamationmark.triangle")
            }
            ScrollView { VStack(alignment: .leading, spacing: 8) {
                Text("Result").font(.headline)
                ForEach(report?.entries ?? []) { entry in
                    Label("\(entry.title) — \(entry.detail)", systemImage:
                            entry.status == .failed ? "exclamationmark.triangle" : "checkmark.circle")
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius)) }
            Spacer()
        }
        .padding(20)
    }

    private func openPreview() {
        showReport = false
        working = true
        let chosen = items.filter { selected.contains($0.id) }
        Task {
            prepared = await Task.detached(priority: .userInitiated) { AppleNotesImport.prepare(chosen) }.value
            working = false
            workflowShown = true
        }
    }

    private func runImport() {
        guard let prepared else { return }
        working = true
        let disk = library.disk
        Task {
            report = await Task.detached(priority: .userInitiated) {
                AppleNotesImport.importPrepared(prepared, into: disk)
            }.value
            await library.refresh()
            showReport = true
            working = false
        }
    }

    private func load() async {
        do {
            items = try await Task.detached(priority: .userInitiated) { try AppleNotesImport.list() }.value
        } catch { self.error = AppLocalization.message(for: error) }
        busy = false
    }

    private func reportCount(_ value: Int, _ label: LocalizedStringKey, symbol: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint)
            Text(value.formatted()).font(.title3.weight(.semibold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }
}
#endif
