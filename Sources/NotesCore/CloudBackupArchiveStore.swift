import Foundation

public enum LibraryBackupFrequency: String, CaseIterable, Codable, Sendable {
    case daily, weekly, monthly

    public func next(after date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let interval: DateComponents
        switch self {
        case .daily: interval = DateComponents(day: 1)
        case .weekly: interval = DateComponents(day: 7)
        case .monthly: interval = DateComponents(month: 1)
        }
        return calendar.date(byAdding: interval, to: date) ?? date.addingTimeInterval(86_400)
    }
}

public struct CloudBackupArchive: Identifiable, Sendable {
    public let id: String
    public let date: Date

    fileprivate init?(name: String) {
        let prefix = "Notrail-Automatic-v1-"
        let suffix = ".notrailbackup"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let value = name.dropFirst(prefix.count).dropLast(suffix.count)
        guard let separator = value.firstIndex(of: "-"),
              let milliseconds = Int64(value[..<separator]), milliseconds > 0,
              UUID(uuidString: String(value[value.index(after: separator)...])) != nil else { return nil }
        id = name
        date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    fileprivate static func filename(at date: Date) -> String {
        "Notrail-Automatic-v1-\(Int64(date.timeIntervalSince1970 * 1_000))-\(UUID().uuidString).notrailbackup"
    }
}

public actor CloudBackupArchiveStore {
    public enum Failure: LocalizedError {
        case unavailable, indexUnavailable, downloadTimedOut, unsavedLibrary

        public var errorDescription: String? {
            switch self {
            case .unavailable: "iCloud Drive is unavailable. Check iCloud Drive in your Apple Account settings."
            case .indexUnavailable: "Couldn’t load the iCloud backup list. Try again."
            case .downloadTimedOut: "The iCloud backup is still downloading. Try again shortly."
            case .unsavedLibrary: "The library couldn’t be saved before making the backup."
            }
        }
    }

    public static let containerIdentifier = "iCloud.com.liquorice.notesprototype"
    private let temporaryDirectory: URL
    private let localDirectory: URL?
    private let manager = FileManager.default

    private struct Location {
        let directory: URL
        let identity: NSObject?
    }

    private struct Entry {
        let archive: CloudBackupArchive
        let url: URL
        let uploaded: Bool
        let uploadError: NSError?
    }

    public init(temporaryDirectory: URL = .temporaryDirectory, localDirectory: URL? = nil) {
        self.temporaryDirectory = temporaryDirectory
        self.localDirectory = localDirectory
    }

    public func archives() async throws -> [CloudBackupArchive] {
        try await entries(in: location()).filter(\.uploaded).map(\.archive)
    }

    /// Returns the earliest date at which checking again would be useful.
    public func maintain(disk: LibraryDisk, frequency: LibraryBackupFrequency, retention: Int,
                         now: Date = .now, prepare: @Sendable () async throws -> Void) async throws -> Date {
        let location = try location()
        let existing = try await entries(in: location)
        let retry = now.addingTimeInterval(15 * 60)
        let latest = existing.first?.archive.date
        let due = latest.map { frequency.next(after: min($0, now)) } ?? now

        try trim(existing, keeping: retention, in: location)
        // Let iCloud finish the pending upload before making another large copy.
        if let newest = existing.first, !newest.uploaded {
            if let error = newest.uploadError { throw error }
            return retry
        }
        guard due <= now else { return due }

        try await prepare()
        try Task.checkCancellation()
        let staging = temporaryDirectory.appending(component: "NotrailCloudStage-\(UUID())", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: staging) }
        let filename = CloudBackupArchive.filename(at: now)
        let package = staging.appending(component: filename, directoryHint: .isDirectory)
        _ = try LibraryBackup.export(from: disk, to: package)
        try Task.checkCancellation()
        try verifyIdentity(location)
        try manager.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let destination = location.directory.appending(component: filename, directoryHint: .isDirectory)
        if localDirectory == nil {
            try manager.setUbiquitous(true, itemAt: package, destinationURL: destination)
            return retry
        }
        try manager.moveItem(at: package, to: destination)
        try trim(try await entries(in: location), keeping: retention, in: location)
        return frequency.next(after: now)
    }

    /// Stages a complete local package. The caller owns the returned temporary directory.
    public func download(_ archive: CloudBackupArchive) async throws -> URL {
        let location = try location()
        let source = location.directory.appending(component: archive.id, directoryHint: .isDirectory)
        if localDirectory == nil {
            try verifyIdentity(location)
            try manager.startDownloadingUbiquitousItem(at: source)
            let deadline = ContinuousClock.now + .seconds(45)
            while true {
                try Task.checkCancellation()
                try verifyIdentity(location)
                let freshURL = URL(filePath: source.path)
                let values = try freshURL.resourceValues(forKeys: [
                    .ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey
                ])
                if values.ubiquitousItemDownloadingStatus == .current { break }
                if let error = values.ubiquitousItemDownloadingError { throw error }
                guard ContinuousClock.now < deadline else { throw Failure.downloadTimedOut }
                try await Task.sleep(for: .milliseconds(500))
            }
        }

        let staging = temporaryDirectory.appending(component: "NotrailCloudDownload-\(UUID())", directoryHint: .isDirectory)
        let target = staging.appending(component: archive.id, directoryHint: .isDirectory)
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            try verifyIdentity(location)
            if localDirectory == nil {
                try coordinatedRead(source, to: target)
            } else {
                try manager.copyItem(at: source, to: target)
            }
            try Task.checkCancellation()
            try verifyIdentity(location)
            return target
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    private func location() throws -> Location {
        if let localDirectory { return Location(directory: localDirectory, identity: nil) }
        guard let identity = manager.ubiquityIdentityToken as? NSObject,
              let container = manager.url(forUbiquityContainerIdentifier: Self.containerIdentifier) else {
            throw Failure.unavailable
        }
        let location = Location(directory: container.appending(component: "LibraryBackups", directoryHint: .isDirectory),
                                identity: identity)
        try verifyIdentity(location)
        return location
    }

    private func verifyIdentity(_ location: Location) throws {
        if let identity = location.identity, !identity.isEqual(manager.ubiquityIdentityToken) {
            throw Failure.unavailable
        }
    }

    private func entries(in location: Location) async throws -> [Entry] {
        let metadata = localDirectory == nil ? try await Self.metadata(in: location.directory) : [:]
        try verifyIdentity(location)
        // Include packages just staged on this device while the metadata index catches up.
        let urls: [URL]
        do {
            urls = try manager.contentsOfDirectory(at: location.directory, includingPropertiesForKeys: nil,
                                                   options: .skipsHiddenFiles)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            urls = []
        }
        var result: [String: Entry] = [:]
        for (url, uploaded) in metadata {
            guard let archive = CloudBackupArchive(name: url.lastPathComponent) else { continue }
            result[archive.id] = Entry(archive: archive, url: url, uploaded: uploaded, uploadError: nil)
        }
        for url in urls {
            guard let archive = CloudBackupArchive(name: url.lastPathComponent),
                  let info = try? url.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey
                  ]),
                  info.isDirectory == true, info.isSymbolicLink != true else { continue }
            let uploaded = localDirectory != nil || info.ubiquitousItemIsUploaded == true || result[archive.id]?.uploaded == true
            result[archive.id] = Entry(archive: archive, url: url, uploaded: uploaded,
                                       uploadError: info.ubiquitousItemUploadingError)
        }
        return result.values.sorted {
            if $0.archive.date != $1.archive.date { return $0.archive.date > $1.archive.date }
            return $0.archive.id > $1.archive.id
        }
    }

    @MainActor
    private static func metadata(in directory: URL) async throws -> [URL: Bool] {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K BEGINSWITH %@ AND %K ENDSWITH %@",
                                      NSMetadataItemFSNameKey, "Notrail-Automatic-v1-",
                                      NSMetadataItemFSNameKey, ".notrailbackup")
        guard query.start() else { throw Failure.indexUnavailable }
        defer { query.stop() }
        let deadline = ContinuousClock.now + .seconds(20)
        repeat {
            try await Task.sleep(for: .milliseconds(150))
            guard ContinuousClock.now < deadline else { throw Failure.indexUnavailable }
        } while query.isGathering
        query.disableUpdates()
        let parent = directory.standardizedFileURL.path
        var result: [URL: Bool] = [:]
        for item in query.results.compactMap({ $0 as? NSMetadataItem }) {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().standardizedFileURL.path == parent else { continue }
            result[url] = (item.value(forAttribute: NSMetadataUbiquitousItemIsUploadedKey) as? Bool) == true
        }
        return result
    }

    private func trim(_ entries: [Entry], keeping retention: Int, in location: Location) throws {
        // Pending uploads never count as recoverable copies and never cause an older uploaded copy to be deleted.
        let excess = entries.filter(\.uploaded).dropFirst(min(max(retention, 1), 30))
        for entry in excess.reversed() {
            try Task.checkCancellation()
            try verifyIdentity(location)
            do {
                if localDirectory == nil {
                    var coordinationError: NSError?
                    var removalError: (any Error)?
                    NSFileCoordinator().coordinate(writingItemAt: entry.url, options: .forDeleting, error: &coordinationError) { url in
                        do { try FileManager.default.removeItem(at: url) }
                        catch { removalError = error }
                    }
                    if let error = coordinationError ?? removalError { throw error }
                } else {
                    try manager.removeItem(at: entry.url)
                }
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // Another device may already have pruned this archive.
            }
        }
    }

    private func coordinatedRead(_ source: URL, to target: URL) throws {
        var coordinationError: NSError?
        var copyError: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do { try FileManager.default.copyItem(at: url, to: target) }
            catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
    }
}
