import Foundation
import NotesCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryBackupPreview: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var exportDocument: LibraryBackupDocument?
    @State private var exportRoot: URL?
    @State private var exportFilename = "Notrail Backup"
    @State private var exporting = false
    @State private var importingBackup = false
    @State private var restoreSource: URL?
    @State private var inspection: LibraryBackupInspection?
    @State private var busy = false
    @State private var message: String?
    var selectedAutomaticArchive: CloudBackupArchive?
    #if os(macOS)
    @State private var applePickerShown = false
    #endif

    private var activeNotes: Int { library.snapshot.activeNotes.count }
    private var folders: Int { library.snapshot.folders.count }
    private var attachments: Int { library.snapshot.notes.reduce(0) { $0 + $1.attachments.count } }

    var body: some View {
        if let selectedAutomaticArchive {
            ZStack {
                if let inspection { restoreSheet(inspection) }
                else { ProgressView("Downloading backup…").padding(40) }
            }
            .task { await prepareCloudRestore(selectedAutomaticArchive) }
            .onDisappear(perform: cleanupRestore)
            .interactiveDismissDisabled(busy)
            .alert("Restore Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) { if inspection == nil { dismiss() } }
            } message: { Text(message ?? "") }
        } else {
            manualBackup
        }
    }

    private var manualBackup: some View {
        NavigationStack {
            Form {
                Section("Offline") {
                    SettingsActionRow("Save Offline Copy…", action: prepareExport)
                        .accessibilityIdentifier("library-backup-export")
                    SettingsActionRow("Restore from File…") { importingBackup = true }
                        .accessibilityIdentifier("library-backup-restore-file")
                }
                .disabled(busy)
                AutomaticBackupSettings().disabled(busy)
                #if os(macOS)
                Section { appleNotesImportRow }.disabled(busy)
                #endif
                Section {
                    LabeledContent("Notes", value: activeNotes.formatted())
                    LabeledContent("Folders", value: folders.formatted())
                    LabeledContent("Attachments", value: attachments.formatted())
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Library Backup")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 560)
        #endif
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentTypes: [.notrailBackup], defaultFilename: exportFilename) { result in
            if case .failure(let error) = result { message = AppLocalization.message(for: error) }
            cleanupExport()
        } onCancellation: {
            cleanupExport()
        }
        .fileImporter(isPresented: $importingBackup, allowedContentTypes: [.notrailBackup]) { result in
            switch result {
            case .success(let url): prepareRestore(url)
            case .failure(let error): message = AppLocalization.message(for: error)
            }
        }
        .sheet(isPresented: Binding(get: { inspection != nil }, set: { if !$0 { cleanupRestore() } })) {
            if let inspection { restoreSheet(inspection).interactiveDismissDisabled(busy) }
        }
        #if os(macOS)
        .sheet(isPresented: $applePickerShown) { AppleNotesImportPicker() }
        #endif
        .alert("Library Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
        .overlay { if busy { ProgressView().padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius)) } }
    }

    #if os(macOS)
    private var appleNotesImportRow: some View {
        SettingsActionRow("Import from Apple Notes") { applePickerShown = true }
    }
    #endif

    private func count(_ value: Int, _ label: LocalizedStringKey, symbol: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint)
            Text(value.formatted()).font(.title3.weight(.semibold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }

    private func prepareExport() {
        guard library.prepareBackupExport() else {
            message = AppLocalization.message(for: CloudBackupArchiveStore.Failure.unsavedLibrary)
            return
        }
        busy = true
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        exportFilename = "Notrail Backup " + formatter.string(from: .now).replacingOccurrences(of: ":", with: "-")
        let filename = exportFilename
        let disk = library.disk
        let temporary = URL.temporaryDirectory.appending(component: "NotrailBackup-\(UUID().uuidString)", directoryHint: .isDirectory)
        Task {
            do {
                let package = try await Task.detached(priority: .userInitiated) {
                    let package = temporary.appending(component: filename + ".notrailbackup", directoryHint: .isDirectory)
                    _ = try LibraryBackup.export(from: disk, to: package)
                    return package
                }.value
                exportRoot = temporary
                let wrapper = try FileWrapper(url: package)
                wrapper.preferredFilename = filename + ".notrailbackup"
                exportDocument = LibraryBackupDocument(directory: wrapper)
                exporting = true
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                message = AppLocalization.message(for: error)
            }
            busy = false
        }
    }

    private func cleanupExport() {
        exportDocument = nil
        if let exportRoot { try? FileManager.default.removeItem(at: exportRoot) }
        exportRoot = nil
    }

    private func prepareRestore(_ selected: URL) {
        busy = true
        let disk = library.disk
        let temporary = URL.temporaryDirectory.appending(component: "NotrailRestore-\(UUID().uuidString)", directoryHint: .isDirectory)
        Task {
            do {
                let preview = try await Task.detached(priority: .userInitiated) {
                    let accessed = selected.startAccessingSecurityScopedResource()
                    defer { if accessed { selected.stopAccessingSecurityScopedResource() } }
                    try FileManager.default.copyItem(at: selected, to: temporary)
                    return try LibraryBackup.inspect(temporary, against: disk)
                }.value
                restoreSource = temporary
                inspection = preview
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                message = AppLocalization.message(for: error)
            }
            busy = false
        }
    }

    private func prepareCloudRestore(_ archive: CloudBackupArchive) async {
        let disk = library.disk
        var downloaded: URL?
        defer {
            if let downloaded { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
        }
        do {
            let url = try await library.automaticBackup.store.download(archive)
            downloaded = url
            let preview = try await Task.detached(priority: .userInitiated) {
                try LibraryBackup.inspect(url, against: disk)
            }.value
            try Task.checkCancellation()
            restoreSource = url
            inspection = preview
            downloaded = nil
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { message = AppLocalization.message(for: error) }
        }
    }

    private func cleanupRestore() {
        inspection = nil
        if let restoreSource {
            let ownedLocation = selectedAutomaticArchive == nil
                ? restoreSource : restoreSource.deletingLastPathComponent()
            try? FileManager.default.removeItem(at: ownedLocation)
        }
        restoreSource = nil
    }

    private func restoreSheet(_ preview: LibraryBackupInspection) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Backup Contents").font(.headline)
                    HStack(spacing: 10) {
                        count(preview.manifest.notes.count, "Notes", symbol: "note.text")
                        count(preview.manifest.folders.count { !$0.isInbox }, "Folders", symbol: "folder")
                        count(preview.manifest.attachmentCount, "Attachments", symbol: "paperclip")
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Changes").font(.headline)
                        restoreRow("New Notes", value: preview.newNotes)
                        restoreRow("New Folders", value: preview.newFolders)
                        if preview.missingAssets > 0 {
                            restoreRow("Missing Attachments", value: preview.missingAssets)
                        }
                        restoreRow("Already Present", value: preview.sameNotes)
                        if preview.changedNotes + preview.changedFolders > 0 {
                            Text("Changed entries: \(preview.changedNotes + preview.changedFolders). They will remain unchanged.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    Button(action: restore) {
                        if preview.missingAssets > 0 { Text("Restore Missing Items") }
                        else { Text("Restore New Items") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !preview.canRestore)
                    Text("Existing notes and folders are not overwritten.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: 580, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Restore Backup")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        cleanupRestore()
                        if selectedAutomaticArchive != nil { dismiss() }
                    }
                    .disabled(busy)
                }
            }
        }
        #if os(macOS)
        .frame(width: 600, height: 510)
        #endif
    }

    private func restoreRow(_ label: LocalizedStringKey, value: Int) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value.formatted()).fontWeight(.semibold)
        }
    }

    private func restore() {
        guard let source = restoreSource else { return }
        guard library.prepareBackupExport() else {
            message = AppLocalization.message(for: CloudBackupArchiveStore.Failure.unsavedLibrary)
            return
        }
        busy = true
        let disk = library.disk
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try LibraryBackup.restore(source, into: disk)
                }.value
                await library.refresh()
                cleanupRestore()
                message = AppLocalization.text("Restored notes: \(result.notes), folders: \(result.folders), attachments: \(result.assets). Skipped changed entries: \(result.skippedChanges).")
            } catch { message = AppLocalization.message(for: error) }
            busy = false
        }
    }
}
