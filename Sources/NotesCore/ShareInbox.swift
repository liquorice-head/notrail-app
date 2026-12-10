import Foundation

/// Handoff between the share extension and the existing, private library.
public struct ShareInbox: Sendable {
    public struct FolderOption: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let parentID: UUID?
        public let isInbox: Bool?
    }

    public struct Catalog: Codable, Equatable, Sendable {
        public let folders: [FolderOption]
        public let defaultFolderID: UUID?

        public init(folders: [Folder] = [], defaultFolderID: UUID? = nil) {
            self.folders = folders.filter { !$0.isDeleted && !$0.isTrips }.sorted(by: Folder.orderedBefore).map {
                FolderOption(id: $0.id, name: $0.name, parentID: $0.parentID, isInbox: $0.isInbox ? true : nil)
            }
            self.defaultFolderID = defaultFolderID
        }

        public var inboxID: UUID? {
            folders.first { $0.parentID == nil && $0.isInbox == true }?.id
                ?? folders.first { $0.parentID == nil && $0.name == "Входящие" }?.id
        }

        public var effectiveDefaultFolderID: UUID? {
            if let selected = folders.first(where: { $0.id == defaultFolderID }) {
                if selected.isInbox != true || selected.parentID == nil { return selected.id }
                if let parent = visibleFolders.first(where: { $0.id == selected.parentID }) { return parent.id }
            }
            return inboxID
        }

        private var visibleFolders: [FolderOption] { folders.filter { $0.isInbox != true || $0.parentID == nil } }

        /// Each path ends with its destination, even for a partially synced tree.
        public var paths: [[FolderOption]] {
            let folders = visibleFolders
            let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return folders.map { folder in
                ancestorPath(to: folder.id, parent: \.parentID) { byID[$0] }
            }
        }
    }

    public struct File: Sendable {
        public let url: URL
        public let attachment: Attachment

        public init(url: URL, attachment: Attachment) {
            self.url = url
            self.attachment = attachment
        }
    }

    public struct Failure: LocalizedError {
        public init() {}
        public var errorDescription: String? { "Couldn’t read the shared content." }
    }

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func shared() -> Self? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.liquorice.notesprototype")
            .map { Self(root: $0.appending(component: "ShareInbox", directoryHint: .isDirectory)) }
    }

    private var catalogURL: URL { root.appending(component: ".catalog.json") }

    public func writeCatalog(_ catalog: Catalog) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(catalog).write(to: catalogURL, options: .atomic)
    }

    public func readCatalog() throws -> Catalog {
        do {
            return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL))
        } catch CocoaError.fileReadNoSuchFile {
            return Catalog()
        }
    }

    public func enqueue(title: String, body: String, files: [File], folderID: UUID? = nil, tags: [String] = []) throws {
        var note = Note(title: title, body: body, folderID: folderID)
        note.tags = NoteTag.unique(tags)
        note.attachments = files.map(\.attachment)
        let manager = FileManager.default
        let staging = root.appending(component: "." + note.id.uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        for file in files {
            try manager.copyItem(at: file.url, to: staging.appending(component: file.attachment.id.uuidString))
        }
        try JSONEncoder().encode(note).write(to: manifest(in: staging))
        // Readers see the complete payload only after this rename on the same volume.
        try manager.moveItem(at: staging, to: root.appending(component: note.id.uuidString, directoryHint: .isDirectory))
    }

    /// Keep any payload that could not be imported so a later refresh can retry it.
    @discardableResult
    public func drain(into disk: LibraryDisk) throws -> [UUID] {
        let manager = FileManager.default
        let entries: [URL]
        do {
            entries = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        var firstError: (any Error)?
        var imported: [UUID] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            do {
                let note = try JSONDecoder().decode(Note.self, from: Data(contentsOf: manifest(in: entry)))
                guard note.id == id else { throw Failure() }
                try disk.importShared(note, from: entry)
                try manager.removeItem(at: entry)
                imported.append(id)
            } catch CocoaError.fileReadNoSuchFile where !manager.fileExists(atPath: entry.path(percentEncoded: false)) {
                // Another window may have finished this same payload.
                continue
            } catch CocoaError.fileNoSuchFile where !manager.fileExists(atPath: entry.path(percentEncoded: false)) {
                continue
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
        return imported
    }

    private func manifest(in directory: URL) -> URL {
        directory.appending(component: "Note.json")
    }
}
