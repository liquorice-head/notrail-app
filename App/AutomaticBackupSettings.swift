import NotesCore
import SwiftUI

struct AutomaticBackupSettings: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.locale) private var locale
    @State private var showArchives = false

    var body: some View {
        @Bindable var backup = library.automaticBackup
        Section {
            Toggle("Automatic Backups", isOn: $backup.enabled)
                .accessibilityIdentifier("automatic-backups-toggle")
            if backup.enabled {
                Picker("Backup Frequency", selection: $backup.frequency) {
                    ForEach(LibraryBackupFrequency.allCases, id: \.self) { frequency in
                        Text(frequency.title).tag(frequency)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("automatic-backups-frequency")
                Picker("Copies to Keep", selection: $backup.retention) {
                    ForEach(1...30, id: \.self) { value in
                        Text(value.formatted(.number.locale(locale))).tag(value)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("automatic-backups-retention")
            }
            SettingsActionRow("iCloud Archives") { showArchives = true }
                .accessibilityIdentifier("automatic-backups-archives")
                .sheet(isPresented: $showArchives) { CloudBackupArchives() }
        } header: {
            Text("iCloud Backup")
        } footer: {
            Text("Full library backups with attachments are saved in iCloud. When the limit is reached, newer backups replace the oldest ones.")
            if let error = backup.errorMessage {
                Text(error).foregroundStyle(.secondary)
            }
        }
    }
}

private extension LibraryBackupFrequency {
    var title: LocalizedStringKey {
        switch self {
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        }
    }
}

private struct CloudBackupArchives: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var archives: [CloudBackupArchive] = []
    @State private var selection: String?
    @State private var loading = true
    @State private var loadError: String?
    @State private var downloadTask: Task<Void, Never>?
    @State private var exportDocument: LibraryBackupDocument?
    @State private var exportPackage: URL?
    @State private var exporting = false
    @State private var restoreSelection: CloudBackupArchive?
    @State private var report: String?
    @State private var reload = 0

    private var selected: CloudBackupArchive? { archives.first { $0.id == selection } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if loading {
                        ProgressView("Loading iCloud archives…")
                    } else if let loadError {
                        Text(loadError)
                        Button("Try Again") { reload += 1 }
                    } else if archives.isEmpty {
                        Text("No iCloud backups yet.")
                    } else {
                        Picker("Archive", selection: $selection) {
                            ForEach(archives) { archive in
                                Text(archive.date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(locale)))
                                    .tag(Optional(archive.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("automatic-backups-archive-picker")
                        SettingsActionRow("Download Copy…", action: download)
                            .accessibilityIdentifier("automatic-backups-download")
                            .disabled(selected == nil || downloadTask != nil)
                        SettingsActionRow("Restore from Backup…") { restoreSelection = selected }
                            .accessibilityIdentifier("automatic-backups-restore")
                            .disabled(selected == nil || downloadTask != nil)
                        if downloadTask != nil { ProgressView("Downloading backup…") }
                    }
                } footer: {
                    Text("These archives are private to your iCloud account and stored separately from your notes.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("iCloud Archives")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 520, height: 300)
        #endif
        .task(id: reload) { await load() }
        .onDisappear { downloadTask?.cancel() }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentTypes: [.notrailBackup],
                      defaultFilename: selected.map { "Notrail Backup " + $0.date.formatted(.iso8601.year().month().day()) }) { result in
            if case .failure(let error) = result { report = AppLocalization.message(for: error) }
            cleanupExport()
        } onCancellation: {
            cleanupExport()
        }
        .sheet(item: $restoreSelection) { archive in
            LibraryBackupPreview(selectedAutomaticArchive: archive)
        }
        .alert("iCloud Archives", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } })) {
            Button("OK", role: .cancel) { report = nil }
        } message: { Text(report ?? "") }
    }

    private func load() async {
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            let found = try await library.automaticBackup.store.archives()
            try Task.checkCancellation()
            archives = found
            if selected == nil { selection = found.first?.id }
        } catch is CancellationError {
        } catch {
            loadError = AppLocalization.message(for: error)
        }
    }

    private func download() {
        guard let selected else { return }
        let store = library.automaticBackup.store
        downloadTask = Task {
            defer { downloadTask = nil }
            var package: URL?
            defer {
                if let package { try? FileManager.default.removeItem(at: package.deletingLastPathComponent()) }
            }
            do {
                let url = try await store.download(selected)
                package = url
                let document = try await Task.detached(priority: .userInitiated) {
                    _ = try LibraryBackup.validate(url)
                    return try LibraryBackupDocument(directory: FileWrapper(url: url))
                }.value
                try Task.checkCancellation()
                exportPackage = url
                exportDocument = document
                package = nil
                exporting = true
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { report = AppLocalization.message(for: error) }
            }
        }
    }

    private func cleanupExport() {
        exportDocument = nil
        if let exportPackage { try? FileManager.default.removeItem(at: exportPackage.deletingLastPathComponent()) }
        exportPackage = nil
    }
}
