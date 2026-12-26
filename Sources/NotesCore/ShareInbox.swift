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
        private let activeTrips: [TripOption]?

        public init(folders: [Folder] = [], defaultFolderID: UUID? = nil, notes: [Note] = []) {
            self.folders = folders.filter { !$0.isDeleted && !$0.isTrips }.sorted(by: Folder.orderedBefore).map {
                FolderOption(id: $0.id, name: $0.name, parentID: $0.parentID, isInbox: $0.isInbox ? true : nil)
            }
            self.defaultFolderID = defaultFolderID
            let trips = notes.filter { $0.isActive && $0.sealed == nil }.compactMap(TripOption.init)
            self.activeTrips = trips.isEmpty ? nil : trips.sorted {
                if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
            }
        }

        public var trips: [TripOption] { activeTrips ?? [] }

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
        try enqueue(id: note.id, files: files, manifestName: "Note.json", payload: note)
    }

    public func enqueueTrip(id: UUID = UUID(), title: String, text: String, links: [URL],
                            destination: TripDestination, files: [File],
                            resolvedCoordinate: Trip.Coordinate? = nil,
                            placement: TripPlacement = .bookmarks) throws {
        let capture = TripCapture(id: id, destination: destination, title: title, text: text,
                                  links: links, attachments: files.map(\.attachment),
                                  resolvedCoordinate: resolvedCoordinate,
                                  placement: placement == .bookmarks ? nil : placement)
        try enqueue(id: id, files: files, manifestName: "Trip.json", payload: capture)
    }

    private func enqueue<Payload: Encodable>(id: UUID, files: [File], manifestName: String, payload: Payload) throws {
        let manager = FileManager.default
        let destination = root.appending(component: id.uuidString, directoryHint: .isDirectory)
        if manager.fileExists(atPath: destination.path) { return }
        let staging = root.appending(component: "." + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        for file in files {
            try manager.copyItem(at: file.url, to: staging.appending(component: file.attachment.id.uuidString))
        }
        try JSONEncoder().encode(payload).write(to: staging.appending(component: manifestName))
        // Readers see the complete payload only after this rename on the same volume.
        do { try manager.moveItem(at: staging, to: destination) }
        catch CocoaError.fileWriteFileExists { return }
    }

    /// Keep any payload that could not be imported so a later refresh can retry it.
    @discardableResult
    public func drain(into disk: LibraryDisk) throws -> [UUID] {
        let manager = FileManager.default
        let entries: [URL]
        do {
            // Apply the first queued replacement first. Directory enumeration
            // order is unspecified and can change between launches.
            let directories = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey],
                                                               options: .skipsHiddenFiles)
            var queued: [(url: URL, date: Date)] = []
            for url in directories {
                let values = try? url.resourceValues(forKeys: [.creationDateKey])
                queued.append((url, values?.creationDate ?? Date.distantPast))
            }
            queued.sort { a, b in
                if a.date == b.date { return a.url.lastPathComponent < b.url.lastPathComponent }
                return a.date < b.date
            }
            entries = queued.map { $0.url }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        var firstError: (any Error)?
        var imported: [UUID] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            do {
                let tripManifest = entry.appending(component: "Trip.json")
                let importedID: UUID
                if manager.fileExists(atPath: tripManifest.path) {
                    let capture = try JSONDecoder().decode(TripCapture.self, from: Data(contentsOf: tripManifest))
                    guard capture.id == id else { throw Failure() }
                    importedID = try disk.importSharedTrip(capture, from: entry)
                } else {
                    let manifest = entry.appending(component: "Note.json")
                    let note = try JSONDecoder().decode(Note.self, from: Data(contentsOf: manifest))
                    guard note.id == id else { throw Failure() }
                    try disk.importShared(note, from: entry)
                    importedID = id
                }
                try manager.removeItem(at: entry)
                imported.append(importedID)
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

}
