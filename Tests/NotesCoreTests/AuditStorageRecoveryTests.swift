import Foundation
import NotesCore
import Testing

struct AuditStorageRecoveryTests {
    @Test func restoringBackupIntoADeletedFolderKeepsItsContentsEditable() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = LibraryDisk(root: root.appending(component: "Original"))
        let target = LibraryDisk(root: root.appending(component: "Target"))
        let parent = try original.save(Folder(name: "Parent"))
        let removed = try original.save(Folder(name: "Removed", parentID: parent.id))
        let child = try original.save(Folder(name: "Child", parentID: removed.id))
        let saved = try original.save(Note(title: "Recovered", body: "Before", folderID: removed.id))
        let nested = try original.save(Note(title: "Keep nested", folderID: child.id))

        for folder in [parent, removed] {
            try target.mergeFromCloud(.folder(folder), previousVersion: nil, files: [])
        }
        try target.deleteFolderPreservingContents(removed.id)

        let backup = root.appending(component: "Before.notrailbackup")
        _ = try LibraryBackup.export(from: original, to: backup)
        #expect(try LibraryBackup.restore(backup, into: target).notes == 2)
        var restored = try target.note(saved.id)
        #expect(restored.folderID == parent.id)
        #expect(try target.snapshot().folders.first { $0.id == child.id }?.parentID == parent.id)
        #expect(try target.note(nested.id).folderID == child.id)
        restored.body = "After"
        #expect(try target.save(restored).body == "After")

        let newBackup = root.appending(component: "After.notrailbackup")
        _ = try LibraryBackup.export(from: target, to: newBackup)
        let roundTrip = LibraryDisk(root: root.appending(component: "RoundTrip"))
        #expect(try LibraryBackup.restore(newBackup, into: roundTrip).notes == 2)
        #expect(try roundTrip.note(saved.id).body == "After")
    }

    @Test func restoringLegacyTrashRecordRepairsItsDeletedFolderReference() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = LibraryDisk(root: root)
        let parent = try disk.save(Folder(name: "Parent"))
        let removed = try disk.save(Folder(name: "Removed", parentID: parent.id))
        var draft = Note(title: "Trashed", body: "Keep the text", folderID: removed.id)
        draft.apply(.trash)
        let trashed = try disk.save(draft)
        try disk.deleteFolderPreservingContents(removed.id)

        // Older versions could restore the record without repairing its folder.
        let record = root.appending(path: "Notes/\(trashed.id.uuidString).json")
        try JSONEncoder().encode(trashed).write(to: record, options: .atomic)
        var restore = try disk.note(trashed.id)
        restore.apply(.restoreFromTrash)
        let restored = try disk.save(restore)
        #expect(restored.isActive && restored.folderID == parent.id)
        #expect(restored.body == trashed.body)
    }

    @Test func damagedNoteDoesNotBlockOpeningOrBackingUpIntactNotes() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = LibraryDisk(root: root.appending(component: "Library"))
        let healthyAttachment = Attachment(name: "intact.pdf", type: "com.adobe.pdf")
        let bytes = Data("Intact document".utf8)
        try disk.saveAttachment(bytes, as: healthyAttachment)
        var healthy = Note(title: "Healthy", body: "Restorable")
        healthy.attachments = [healthyAttachment]
        healthy = try disk.save(healthy)
        let shared = Attachment(name: "shared.pdf", type: "com.adobe.pdf")
        try disk.saveAttachment(Data("Shared with a damaged record".utf8), as: shared)
        var damaged = Note(title: "Damaged")
        damaged.attachments = [shared]
        damaged = try disk.save(damaged)
        var expired = Note(title: "Expired")
        expired.attachments = [shared]
        expired.apply(.trash, at: .distantPast)
        expired = try disk.save(expired)
        let relativePath = "Notes/\(damaged.id.uuidString).json"
        let record = disk.root.appending(path: relativePath)
        let damagedBytes = Data("{\"title\":".utf8)
        try damagedBytes.write(to: record, options: .atomic)

        try disk.seedIfNeeded()
        let visible = try disk.snapshot()
        #expect(visible.notes == [healthy])
        #expect(visible.hasDamagedNoteRecord(damaged.id))
        #expect(try disk.note(expired.id) == expired)
        #expect(try Data(contentsOf: record) == damagedBytes)
        #expect(FileManager.default.fileExists(atPath: disk.attachmentURL(shared).path))
        healthy.body = "Edited while the damaged record remains on disk"
        healthy = try disk.save(healthy)

        let backup = root.appending(component: "Backup.notrailbackup")
        let manifest = try LibraryBackup.export(from: disk, to: backup)
        #expect(manifest.notes == [healthy])
        #expect(try Data(contentsOf: backup.appending(path: "Recovery/\(relativePath)")) == damagedBytes)
        #expect(try Data(contentsOf: record) == damagedBytes)
        let restored = LibraryDisk(root: root.appending(component: "Restored"))
        #expect(try LibraryBackup.restore(backup, into: restored).notes == 1)
        #expect(try restored.note(healthy.id) == healthy)
        #expect(try Data(contentsOf: restored.attachmentURL(healthyAttachment)) == bytes)
    }

    @Test func damagedFolderDoesNotHideItsIntactNotesFromBackup() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = LibraryDisk(root: root.appending(component: "Library"))
        let damaged = try disk.save(Folder(name: "Damaged"))
        let healthy = try disk.save(Note(title: "Healthy", folderID: damaged.id))
        let relativePath = "Folders/\(damaged.id.uuidString).json"
        let record = disk.root.appending(path: relativePath)
        let damagedBytes = Data("null".utf8)
        try damagedBytes.write(to: record, options: .atomic)

        #expect(try disk.snapshot().notes.first?.id == healthy.id)
        let backup = root.appending(component: "Backup.notrailbackup")
        let manifest = try LibraryBackup.export(from: disk, to: backup)
        #expect(manifest.notes.first?.folderID == nil)
        #expect(try Data(contentsOf: backup.appending(path: "Recovery/\(relativePath)")) == damagedBytes)
        #expect(try disk.note(healthy.id).folderID == damaged.id)
        let restored = LibraryDisk(root: root.appending(component: "Restored"))
        #expect(try LibraryBackup.restore(backup, into: restored).notes == 1)
        #expect(try restored.note(healthy.id).title == healthy.title)
    }
}
