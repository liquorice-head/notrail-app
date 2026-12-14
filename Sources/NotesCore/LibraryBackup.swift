import CryptoKit
import Foundation

/// The Markdown tree is for reading. This manifest preserves the exact native
/// records, including encrypted notes, edit history, boards, trips and appearance.
public struct LibraryBackupManifest: Codable, Sendable {
    public struct Asset: Codable, Sendable {
        public var id: UUID
        public var byteCount: Int
        public var sha256: String
    }

    public var formatVersion: Int
    public var exportedAt: Date
    public var folders: [Folder]
    public var notes: [Note]
    public var appearance: LibraryAppearance?
    public var assets: [Asset]

    public var attachmentCount: Int { assets.count }
}

public struct LibraryBackupInspection: Sendable {
    public var manifest: LibraryBackupManifest
    public var newFolders: Int
    public var changedFolders: Int
    public var newNotes: Int
    public var changedNotes: Int
    public var sameNotes: Int
    public var appearanceWillRestore: Bool
}

public struct LibraryBackupResult: Sendable {
    public var folders: Int
    public var notes: Int
    public var assets: Int
    public var skippedChanges: Int
}

public enum LibraryBackup {
    public enum Failure: LocalizedError {
        case invalidPackage, unsupportedVersion, missingAsset(UUID), damagedAsset(UUID), assetConflict(UUID)

        public var errorDescription: String? {
            switch self {
            case .invalidPackage: "This folder is not a Notrail backup."
            case .unsupportedVersion: "This backup version is not supported yet."
            case .missingAsset: "An attachment is missing from the backup."
            case .damagedAsset: "An attachment in the backup is damaged."
            case .assetConflict: "The library contains a different attachment with the same identifier."
            }
        }
    }

    public static func export(from disk: LibraryDisk, to destination: URL) throws -> LibraryBackupManifest {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            let assetsDirectory = destination.appending(component: "Attachments", directoryHint: .isDirectory)
            let notesDirectory = destination.appending(component: "Notes", directoryHint: .isDirectory)
            try manager.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
            try manager.createDirectory(at: notesDirectory, withIntermediateDirectories: true)
            let (snapshot, damagedRecords, assetIDs) = try disk.withBackupSnapshot { snapshot, damagedRecords in
                let noteAssets = snapshot.notes.flatMap { $0.attachments + ($0.background?.assets ?? []) }
                let folderAssets = snapshot.folders.flatMap { $0.background?.assets ?? [] }
                let referenced = noteAssets + folderAssets + (snapshot.appearance?.assets ?? [])
                var copied = Set<UUID>()
                for attachment in referenced where copied.insert(attachment.id).inserted {
                    try Task.checkCancellation()
                    let source = disk.attachmentURL(attachment)
                    let target = assetsDirectory.appending(component: attachment.id.uuidString)
                    guard manager.fileExists(atPath: source.path) else { throw Failure.missingAsset(attachment.id) }
                    try manager.copyItem(at: source, to: target)
                }
                return (snapshot, damagedRecords, copied)
            }
            let folderIDs = Set(snapshot.folders.map(\.id))
            // A synchronized folder can be missing locally, and a damaged
            // folder could not be decoded. Keep these placement fixes in the
            // export so the live records can retain their original references.
            var folders = snapshot.folders
            for index in folders.indices {
                if let id = folders[index].parentID, !folderIDs.contains(id) {
                    folders[index].parentID = nil
                    folders[index].sortOrder = nil
                }
            }
            var notes = snapshot.notes
            for index in notes.indices {
                if let id = notes[index].folderID, !folderIDs.contains(id) {
                    notes[index].folderID = nil
                    notes[index].folderPinID = nil
                    notes[index].folderPinnedAt = nil
                }
            }
            let entries = try assetIDs.sorted { $0.uuidString < $1.uuidString }.map { id in
                let file = assetsDirectory.appending(component: id.uuidString)
                let (bytes, digest) = try fingerprint(file)
                return LibraryBackupManifest.Asset(id: id, byteCount: bytes, sha256: digest)
            }
            let foldersByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
            for note in notes {
                try Task.checkCancellation()
                var directory = notesDirectory
                if note.trashedAt != nil { directory.append(component: "Trash") }
                else if note.archivedAt != nil { directory.append(component: "Archive") }
                var path: [Folder] = []
                var cursor = note.folderID
                var visited = Set<UUID>()
                while let id = cursor, visited.insert(id).inserted, let folder = foldersByID[id] {
                    path.insert(folder, at: 0)
                    cursor = folder.parentID
                }
                for folder in path { directory.append(component: safeName(folder.name) + "--" + folder.id.uuidString) }
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                let title = note.sealed == nil ? note.displayTitle : "Protected Note"
                let name = safeName(title) + "--" + note.id.uuidString + ".md"
                var markdown: String
                if note.sealed != nil {
                    markdown = "# Protected Note\n\nContent is encrypted. Restore this folder through Notrail.\n"
                } else {
                    markdown = note.markdownForExport(title: note.title) + "\n"
                    if !note.attachments.isEmpty {
                        let relativeRoot = String(repeating: "../", count: path.count + 1 + (note.trashedAt != nil || note.archivedAt != nil ? 1 : 0))
                        markdown += "\n## Attachments\n"
                        for attachment in note.attachments {
                            markdown += "\n[\(attachment.name.replacingOccurrences(of: "]", with: "\\]"))](\(relativeRoot)Attachments/\(attachment.id.uuidString))"
                        }
                        markdown += "\n"
                    }
                }
                try Data(markdown.utf8).write(to: directory.appending(component: name), options: .atomic)
            }
            let manifest = LibraryBackupManifest(formatVersion: 1, exportedAt: .now,
                                                  folders: folders, notes: notes,
                                                  appearance: snapshot.appearance, assets: entries)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: destination.appending(component: "manifest.json"), options: .atomic)
            var readme = "The Markdown files are for reading. For exact restoration of metadata and attachments, open this folder in Notrail.\n"
            if !damagedRecords.isEmpty {
                let recovery = destination.appending(component: "Recovery", directoryHint: .isDirectory)
                for (path, data) in damagedRecords {
                    try Task.checkCancellation()
                    let file = recovery.appending(path: path)
                    try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
                }
                readme += "\nThis backup contains the readable library records. Recovery contains the original bytes of damaged records for manual recovery. Notrail does not restore those records or files referenced only by them.\n"
            }
            try Data(readme.utf8).write(to: destination.appending(component: "README.txt"), options: .atomic)
            return manifest
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    public static func inspect(_ source: URL, against disk: LibraryDisk) throws -> LibraryBackupInspection {
        let manifest = try validate(source)
        let current = try disk.snapshot()
        let folders = Dictionary(uniqueKeysWithValues: current.folders.map { ($0.id, $0) })
        let notes = Dictionary(uniqueKeysWithValues: current.notes.map { ($0.id, $0) })
        return LibraryBackupInspection(manifest: manifest,
            newFolders: manifest.folders.filter { !$0.isSystemFolder && folders[$0.id] == nil }.count,
            changedFolders: manifest.folders.filter { folder in
                !folder.isSystemFolder && (folders[folder.id].map { $0 != folder } ?? false)
            }.count,
            newNotes: manifest.notes.filter { notes[$0.id] == nil }.count,
            changedNotes: manifest.notes.filter { note in notes[note.id].map { $0 != note } ?? false }.count,
            sameNotes: manifest.notes.filter { note in notes[note.id] == note }.count,
            appearanceWillRestore: current.appearance == nil && manifest.appearance != nil)
    }

    public static func restore(_ source: URL, into disk: LibraryDisk) throws -> LibraryBackupResult {
        let manifest = try validate(source)
        return try disk.installBackup(manifest, from: source)
    }

    public static func validate(_ source: URL) throws -> LibraryBackupManifest {
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalidPackage }
        let manifestURL = source.appending(component: "manifest.json")
        guard let manifest = try? JSONDecoder().decode(LibraryBackupManifest.self, from: Data(contentsOf: manifestURL)) else {
            throw Failure.invalidPackage
        }
        guard manifest.formatVersion == 1 else { throw Failure.unsupportedVersion }
        guard Set(manifest.notes.map(\.id)).count == manifest.notes.count,
              Set(manifest.folders.map(\.id)).count == manifest.folders.count,
              Set(manifest.assets.map(\.id)).count == manifest.assets.count else { throw Failure.invalidPackage }
        let assetIDs = Set(manifest.assets.map(\.id))
        let references = manifest.notes.flatMap { $0.attachments + ($0.background?.assets ?? []) }
            + manifest.folders.flatMap { $0.background?.assets ?? [] } + (manifest.appearance?.assets ?? [])
        guard references.allSatisfy({ assetIDs.contains($0.id) }),
              manifest.notes.allSatisfy({ $0.trip == nil || $0.hasValidTrip }),
              manifest.notes.allSatisfy({ note in note.folderID == nil || manifest.folders.contains(where: { $0.id == note.folderID }) }) else {
            throw Failure.invalidPackage
        }
        let folders = Dictionary(uniqueKeysWithValues: manifest.folders.map { ($0.id, $0) })
        for folder in manifest.folders {
            var current = folder.parentID
            var visited: Set<UUID> = [folder.id]
            while let id = current {
                guard visited.insert(id).inserted, let parent = folders[id] else { throw Failure.invalidPackage }
                current = parent.parentID
            }
        }
        for asset in manifest.assets {
            let url = source.appending(component: "Attachments", directoryHint: .isDirectory)
                .appending(component: asset.id.uuidString)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.missingAsset(asset.id) }
            let (bytes, digest) = try fingerprint(url)
            guard bytes == asset.byteCount, digest == asset.sha256 else { throw Failure.damagedAsset(asset.id) }
        }
        return manifest
    }

    private static func fingerprint(_ file: URL) throws -> (Int, String) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var bytes = 0
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            bytes += data.count
            hash.update(data: data)
        }
        return (bytes, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func safeName(_ name: String) -> String {
        let candidate = name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((candidate.isEmpty ? "Untitled" : candidate).prefix(60))
    }
}
