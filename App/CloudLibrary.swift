import CloudKit
import Foundation
import NotesCore
import OSLog

struct CloudSyncStatus: Equatable, Sendable {
    enum Issue: Equatable, Sendable {
        case unavailable, differentAccount, localLibrary, pendingUploads, pendingDownloads, conflict
    }

    var pendingChanges: Int?
    var lastSuccess: Date?
    var issue: Issue?
    var isWorking = false
    var protectionConflicts: Set<UUID> = []
}

actor CloudLibrary: CKSyncEngineDelegate {
    static let preference = "syncNotesWithiCloud"

    private struct Receipt: Codable {
        let version: String
        let systemFields: Data
        var noteState: CloudNoteMergeBase?
    }

    private struct State: Codable {
        var account: String?
        var engine: CKSyncEngine.State.Serialization?
        var tracksPresentationZone: Bool?
        var tracksAppearanceStyles: Bool?
        var receipts: [String: Receipt] = [:]
        var failedDownloads: Set<String> = []
        var lastSuccessfulSync: Date?
        var protectionConflicts: [String: String]?
    }

    private let zone: CKRecordZone
    private let presentationZone: CKRecordZone
    private let defaults: UserDefaults
    private let automaticallySync: Bool
    private let eagerSync: Bool
    private static let recordType = "LibraryItem"
    private static let log = Logger(subsystem: "com.liquorice.notesprototype", category: "iCloud")

    private enum DownloadFailure: Error {
        case wrongRecordType, missingPayload, invalidChecksum, invalidIdentity, missingAssets
    }

    enum ProtectionRecoveryError: Error {
        case conflictChanged
    }

    private let disk: LibraryDisk
    private let didDownload: @MainActor @Sendable () async -> Void
    private let stateURL: URL
    private let stagingURL: URL
    private var state = State()
    private var engine: CKSyncEngine?
    private var starting = false
    private var fetchAfterStart = false
    private var retryingDownloads = false
    private var localItems: [String: CloudLibraryItem] = [:]
    private var sendTask: Task<Void, Never>?
    private var sendAgain = false
    private var sendEncounteredFailure = false
    private var fetching = false
    private var pendingVersions: [String: String]?
    private var failedUploads: Set<String> = []
    private var conflicts: Set<String> = []
    private var startupIssue: CloudSyncStatus.Issue?
    private var localScanFailed = false
    private var requestFailed = false
    private var activeFetches = 0
    private var completedFetchZone = false
    private var failedFetchZones: Set<CKRecordZone.ID> = []
    private var failedZoneSaves: Set<CKRecordZone.ID> = []
    private var session = UUID()
    private struct UploadSession {
        let directory: URL
        var activeSends = 0
        var noteStatesByVersion: [String: CloudNoteMergeBase] = [:]
    }
    private var uploads: [ObjectIdentifier: UploadSession] = [:]

    init(disk: LibraryDisk, zoneName: String = "NotesLibrary", preferencesSuite: String? = nil,
         automaticallySync: Bool = true, eagerSync: Bool? = nil,
         didDownload: @escaping @MainActor @Sendable () async -> Void) {
        self.disk = disk
        zone = CKRecordZone(zoneName: zoneName)
        presentationZone = CKRecordZone(zoneName: Self.presentationZoneName(for: zoneName))
        self.defaults = preferencesSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.automaticallySync = automaticallySync
        self.eagerSync = eagerSync ?? automaticallySync
        self.didDownload = didDownload
        stateURL = disk.root.appending(component: ".cloud-state")
        stagingURL = disk.root.appending(component: ".cloud-uploads", directoryHint: .isDirectory)
    }

    static func presentationZoneName(for zoneName: String) -> String {
        zoneName + "-Presentation"
    }

    func status() -> CloudSyncStatus {
        guard defaults.bool(forKey: Self.preference) else { return CloudSyncStatus() }
        let issue: CloudSyncStatus.Issue?
        if let startupIssue { issue = startupIssue }
        else if localScanFailed { issue = .localLibrary }
        else if !conflicts.isEmpty || state.protectionConflicts?.isEmpty == false { issue = .conflict }
        else if !failedUploads.isEmpty { issue = .pendingUploads }
        else if !state.failedDownloads.isEmpty { issue = .pendingDownloads }
        else if requestFailed || !failedFetchZones.isEmpty || !failedZoneSaves.isEmpty { issue = .unavailable }
        else { issue = nil }
        return CloudSyncStatus(pendingChanges: pendingVersions?.count, lastSuccess: state.lastSuccessfulSync,
                               issue: issue, isWorking: starting || fetching || retryingDownloads || activeFetches > 0
                               || engine.flatMap { uploads[ObjectIdentifier($0)]?.activeSends }.map { $0 > 0 } == true,
                               protectionConflicts: protectionConflictIDs())
    }

    func protectionConflictIDs() -> Set<UUID> {
        guard engine != nil, defaults.bool(forKey: Self.preference), let names = state.protectionConflicts?.keys else { return [] }
        return Set(names.compactMap { UUID(uuidString: String($0.dropFirst("note-".count))) })
    }

    func resolveProtectionConflict(_ id: UUID, password: String) async throws -> (note: Note, key: Data) {
        let name = CloudLibraryItem.deletedNote(id: id, modified: .distantPast).recordName
        guard let engine, defaults.bool(forKey: Self.preference),
              let failedVersion = state.protectionConflicts?[name] else {
            throw ProtectionRecoveryError.conflictChanged
        }
        let expectedID = recordID(name)
        let record = try await engine.database.record(for: expectedID)
        guard self.engine === engine, defaults.bool(forKey: Self.preference), record.recordID == expectedID else {
            throw ProtectionRecoveryError.conflictChanged
        }
        let (item, version) = try validatedPayload(for: record)
        guard version == failedVersion else {
            receive(record)
            saveState()
            await didDownload()
            queueLocalChanges()
            throw ProtectionRecoveryError.conflictChanged
        }
        let local = try disk.note(id)
        guard case .note(let remote) = item, remote.id == id, local.trashedAt == nil, remote.trashedAt == nil,
              (local.sealed == nil) != (remote.sealed == nil),
              let envelope = local.sealed ?? remote.sealed else {
            throw ProtectionRecoveryError.conflictChanged
        }
        let protected = local.sealed == nil ? remote : local
        let receiptVersion = state.receipts[name]?.version
        let key = try await Task.detached(priority: .userInitiated) {
            let key = try Vault.derive(password: password, salt: envelope.salt)
            _ = try Vault.open(protected, key: key)
            return key
        }.value
        try Task.checkCancellation()
        guard self.engine === engine, defaults.bool(forKey: Self.preference),
              failedVersion == state.protectionConflicts?[name], receiptVersion == state.receipts[name]?.version else {
            throw ProtectionRecoveryError.conflictChanged
        }
        do {
            try installDownload(record, item: item, version: version, protectionKey: key,
                                expectedLocalRevision: local.revision)
        } catch LibraryDisk.Failure.conflict, LibraryDisk.Failure.missing {
            throw ProtectionRecoveryError.conflictChanged
        }
        let saved = try disk.note(id)
        saveState()
        queueLocalChanges()
        return (saved, key)
    }

    func retrySync() async {
        await activate(fetch: true)
        await sendNow()
    }

    private func clearTransientStatus() {
        pendingVersions = nil
        failedUploads.removeAll()
        conflicts.removeAll()
        localScanFailed = false
        requestFailed = false
        activeFetches = 0
        completedFetchZone = false
        failedFetchZones.removeAll()
        failedZoneSaves.removeAll()
    }

    func activate(fetch: Bool) async {
        guard defaults.bool(forKey: Self.preference) else {
            let previous = engine
            engine = nil
            session = UUID()
            sendTask?.cancel()
            sendTask = nil
            fetching = false
            fetchAfterStart = false
            clearTransientStatus()
            startupIssue = nil
            await previous?.cancelOperations()
            return
        }
        if starting {
            if fetch { fetchAfterStart = true }
            return
        }
        if engine == nil {
            starting = true
            defer { starting = false }
            do {
                let container = CKContainer(identifier: "iCloud.com.liquorice.notesprototype")
                let account = try await container.userRecordID().recordName
                guard defaults.bool(forKey: Self.preference) else { return }
                do {
                    state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
                } catch CocoaError.fileReadNoSuchFile {
                    state = State()
                }
                // Keep the offline library tied to its first iCloud account.
                guard state.account == nil || state.account == account else {
                    startupIssue = .differentAccount
                    return
                }
                state.account = account
                if state.tracksPresentationZone != true || state.tracksAppearanceStyles != true {
                    // Earlier clients can advance past records they ignore.
                    // Replay the database once. Local records and receipts survive,
                    // so pending saves are rebuilt without rewriting unchanged items.
                    state.engine = nil
                    state.tracksPresentationZone = true
                    state.tracksAppearanceStyles = true
                }
                // A newly enabled client must fetch the real library, not create
                // random demo records and upload them before its first fetch.
                try disk.seedIfNeeded(includeSamples: false)
                try persist()
                var configuration = CKSyncEngine.Configuration(database: container.privateCloudDatabase,
                                                              stateSerialization: state.engine, delegate: self)
                configuration.automaticallySync = automaticallySync
                let created = CKSyncEngine(configuration)
                engine = created
                startupIssue = nil
                uploads[ObjectIdentifier(created)] = UploadSession(directory: stagingURL.appending(component: UUID().uuidString))
                if state.engine == nil {
                    scheduleZoneCreation(zone, using: created)
                    scheduleZoneCreation(presentationZone, using: created)
                }
                queueLocalChanges()
            } catch {
                startupIssue = error is CKError ? .unavailable : .localLibrary
                Self.log.error("Cannot start iCloud sync: \(error.localizedDescription)")
                return
            }
        }
        guard let engine else { return }
        let shouldFetch = fetch || fetchAfterStart
        fetchAfterStart = false
        // Collect durable local writes before any network wait, even during an existing fetch.
        if shouldFetch { queueLocalChanges() }
        await retryDownloads(using: engine)
        if shouldFetch, self.engine === engine, defaults.bool(forKey: Self.preference) {
            guard !fetching else { return }
            fetching = true
            defer { if self.engine === engine { fetching = false } }
            do { try await engine.fetchChanges() }
            catch {
                if self.engine === engine, !(error is CancellationError) { requestFailed = true }
                Self.log.debug("CloudKit fetch deferred: \(error.localizedDescription)")
            }
        }
    }

    /// Called after a durable local save, including changes arriving through MCP.
    func localChangesDidSave() async {
        if engine == nil {
            await activate(fetch: false)
        } else {
            queueLocalChanges()
        }
    }

    /// Finish an already scheduled send when leaving the foreground.
    func sendNow() async {
        if engine == nil { await activate(fetch: false) }
        queueLocalChanges(scheduleSend: false)
        scheduleSend(delay: .zero)
        await sendTask?.value
    }

    func queueLocalChanges(scheduleSend: Bool = true) {
        guard !Task.isCancelled, let engine, defaults.bool(forKey: Self.preference) else { return }
        do {
            let items = try disk.cloudItems()
            localItems = Dictionary(uniqueKeysWithValues: items.map { ($0.recordName, $0) })
            var seededLegacyReceipt = false
            var pending: [String: String] = [:]
            let changes = try items.compactMap { item -> CKSyncEngine.PendingRecordZoneChange? in
                let name = item.recordName
                let version = try item.version()
                if let receipt = state.receipts[name], receipt.version == version {
                    if receipt.noteState?.hasAttachmentMembership != true, let noteState = CloudNoteMergeBase(item) {
                        state.receipts[name]?.noteState = noteState
                        seededLegacyReceipt = true
                    }
                    return nil
                }
                pending[name] = version
                guard !state.failedDownloads.contains(name) else { return nil }
                return .saveRecord(recordID(for: item))
            }
            pendingVersions = pending
            localScanFailed = false
            failedUploads = failedUploads.intersection(pending.keys)
            if seededLegacyReceipt { saveState() }
            if !changes.isEmpty { engine.state.add(pendingRecordZoneChanges: changes) }
            if scheduleSend, !changes.isEmpty || !engine.state.pendingDatabaseChanges.isEmpty {
                self.scheduleSend()
            }
        } catch {
            pendingVersions = nil
            localScanFailed = true
            Self.log.error("Cannot read local iCloud changes: \(error.localizedDescription)")
        }
    }

    private func scheduleSend(delay: Duration = .milliseconds(400)) {
        guard eagerSync, engine != nil, defaults.bool(forKey: Self.preference) else { return }
        sendAgain = true
        // Coalesce from the first save instead of postponing on every keystroke.
        guard sendTask == nil else { return }
        let token = session
        // CloudKit delegate callbacks carry a task-local reentrancy guard.
        // A normal Task inherits it even after the callback returns, so a send
        // queued while receiving changes can trap inside CKSyncEngine.
        sendTask = Task.detached { [self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            await sendQueuedChanges(session: token)
        }
    }

    private func sendQueuedChanges(session token: UUID) async {
        guard token == session, let engine else { return }
        defer { if token == session { sendTask = nil } }
        while token == session, self.engine === engine, defaults.bool(forKey: Self.preference), !Task.isCancelled {
            sendAgain = false
            sendEncounteredFailure = false
            queueLocalChanges(scheduleSend: false)
            guard !engine.state.pendingRecordZoneChanges.isEmpty || !engine.state.pendingDatabaseChanges.isEmpty else { return }
            do { try await engine.sendChanges() }
            catch {
                // Keep pending work in CKSyncEngine. Its scheduler handles offline
                // recovery and server retry-after limits without a busy retry loop.
                if self.engine === engine, !(error is CancellationError) { requestFailed = true }
                Self.log.debug("Immediate CloudKit send deferred: \(error.localizedDescription)")
                return
            }
            guard sendAgain, !sendEncounteredFailure else { return }
        }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // Manual sends can overlap the engine's scheduled sends. Keep asset
        // snapshots alive until all sends for that engine finish. Also clean up
        // a retired engine without letting its callbacks modify the new state.
        let key = ObjectIdentifier(syncEngine)
        switch event {
        case .willSendChanges:
            uploads[key]?.activeSends += 1
            return
        case .didSendChanges:
            if var upload = uploads[key] {
                upload.activeSends = max(0, upload.activeSends - 1)
                if upload.activeSends == 0 {
                    upload.noteStatesByVersion.removeAll()
                    try? FileManager.default.removeItem(at: upload.directory)
                }
                uploads[key] = upload.activeSends == 0 && engine !== syncEngine ? nil : upload
            }
            return
        default: break
        }
        guard engine === syncEngine, defaults.bool(forKey: Self.preference) else { return }
        switch event {
        case .stateUpdate(let update):
            state.engine = update.stateSerialization
            saveState()
        case .accountChange(let change):
            if case .signIn(let account) = change.changeType, account.recordName == state.account { return }
            engine = nil
            session = UUID()
            sendTask?.cancel()
            sendTask = nil
            fetching = false
            clearTransientStatus()
            if case .switchAccounts = change.changeType { startupIssue = .differentAccount }
            else { startupIssue = .unavailable }
        case .fetchedDatabaseChanges(let changes):
            let deletedZones = changes.deletions.compactMap { managedZone(for: $0.zoneID) }
            guard !deletedZones.isEmpty else { return }
            let deletedIDs = Set(deletedZones.map(\.zoneID))
            state.receipts = state.receipts.filter { !deletedIDs.contains(recordID($0.key).zoneID) }
            state.failedDownloads = state.failedDownloads.filter { !deletedIDs.contains(recordID($0).zoneID) }
            conflicts = conflicts.intersection(state.failedDownloads)
            state.protectionConflicts = state.protectionConflicts?.filter { state.failedDownloads.contains($0.key) }
            for deletedZone in deletedZones { scheduleZoneCreation(deletedZone, using: syncEngine) }
            queueLocalChanges()
            saveState()
        case .fetchedRecordZoneChanges(let changes):
            for deletion in changes.deletions where manages(deletion.recordID) {
                state.receipts[deletion.recordID.recordName] = nil
                state.failedDownloads.remove(deletion.recordID.recordName)
                conflicts.remove(deletion.recordID.recordName)
                state.protectionConflicts?[deletion.recordID.recordName] = nil
            }
            let records = changes.modifications.map(\.record).filter { manages($0.recordID) }
            for record in records { receive(record) }
            saveState()
            if !records.isEmpty { await didDownload() }
            queueLocalChanges()
        case .willFetchChanges:
            if activeFetches == 0 { completedFetchZone = false }
            activeFetches += 1
        case .didFetchRecordZoneChanges(let result):
            guard managedZone(for: result.zoneID) != nil else { return }
            if result.error == nil {
                completedFetchZone = true
                failedFetchZones.remove(result.zoneID)
            } else {
                failedFetchZones.insert(result.zoneID)
            }
        case .didFetchChanges:
            activeFetches = max(0, activeFetches - 1)
            await retryDownloads(using: syncEngine)
            if engine === syncEngine, activeFetches == 0, completedFetchZone,
               failedFetchZones.isEmpty, state.failedDownloads.isEmpty {
                state.lastSuccessfulSync = .now
                requestFailed = false
                saveState()
            }
        case .sentDatabaseChanges(let changes):
            for zone in changes.savedZones { failedZoneSaves.remove(zone.zoneID) }
            for failure in changes.failedZoneSaves where managedZone(for: failure.zone.zoneID) != nil {
                failedZoneSaves.insert(failure.zone.zoneID)
            }
        case .sentRecordZoneChanges(let changes):
            if !changes.failedRecordSaves.isEmpty { sendEncounteredFailure = true }
            var acknowledged = false
            for record in changes.savedRecords where manages(record.recordID) {
                remember(record)
                let name = record.recordID.recordName
                let version: String? = record["version"]
                if pendingVersions?[name] == version { pendingVersions?[name] = nil }
                failedUploads.remove(name)
                acknowledged = true
                Self.log.info("CloudKit acknowledged save of \(record.recordID.recordName, privacy: .private(mask: .hash))")
            }
            for failure in changes.failedRecordSaves {
                let id = failure.record.recordID
                guard manages(id) else { continue }
                Self.log.debug("CloudKit save of \(id.recordName, privacy: .private(mask: .hash)) failed with code \(failure.error.code.rawValue)")
                switch failure.error.code {
                case .serverRecordChanged:
                    if let receipt = state.receipts[id.recordName], receipt.noteState?.hasAttachmentMembership != true,
                       let ancestor = failure.error.ancestorRecord, ancestor.recordID == id,
                       let (item, version) = try? validatedPayload(for: ancestor), version == receipt.version {
                        state.receipts[id.recordName]?.noteState = CloudNoteMergeBase(item)
                    }
                    if let record = failure.error.serverRecord, record.recordID == id { receive(record) }
                    else { state.failedDownloads.insert(id.recordName) }
                case .zoneNotFound, .unknownItem:
                    state.receipts[id.recordName] = nil
                    if failure.error.code == .zoneNotFound, let missingZone = managedZone(for: id.zoneID) {
                        scheduleZoneCreation(missingZone, using: syncEngine)
                    }
                    syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
                default:
                    failedUploads.insert(id.recordName)
                    Self.log.debug("CloudKit save deferred: \(failure.error.localizedDescription)")
                }
            }
            if acknowledged, changes.failedRecordSaves.isEmpty {
                state.lastSuccessfulSync = .now
                requestFailed = false
            }
            saveState()
            if changes.failedRecordSaves.contains(where: { $0.error.code == .serverRecordChanged }) {
                await didDownload()
                await retryDownloads(using: syncEngine)
            }
            // A local edit may have arrived while the previous version was uploading.
            if !changes.savedRecords.isEmpty || changes.failedRecordSaves.contains(where: { $0.error.code == .serverRecordChanged }) {
                queueLocalChanges()
            }
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard engine === syncEngine, defaults.bool(forKey: Self.preference) else { return nil }
        // An edit may have landed while the preceding batch was on the network.
        queueLocalChanges(scheduleSend: false)
        guard !localScanFailed else { return nil }
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        var records: [CKRecord] = []
        for change in changes {
            guard case .saveRecord(let id) = change, manages(id) else { continue }
            let name = id.recordName
            guard !state.failedDownloads.contains(name) else { continue }
            guard let item = localItems[name], recordID(for: item) == id else {
                syncEngine.state.remove(pendingRecordZoneChanges: [change])
                continue
            }
            do {
                let payload = try item.payload()
                let version = CloudLibraryItem.version(of: payload)
                guard version != state.receipts[name]?.version else {
                    syncEngine.state.remove(pendingRecordZoneChanges: [change])
                    continue
                }
                records.append(try makeRecord(id: id, item: item, payload: payload, version: version))
                if records.count == 100 { break }
            } catch {
                failedUploads.insert(name)
                Self.log.error("Cannot stage iCloud upload of \(name, privacy: .private(mask: .hash)): \(error.localizedDescription)")
            }
        }
        return records.isEmpty ? nil : .init(recordsToSave: records)
    }

    private func makeRecord(id: CKRecord.ID, item: CloudLibraryItem, payload: Data, version: String) throws -> CKRecord {
        let record: CKRecord
        if let receipt = state.receipts[id.recordName] {
            let decoder = try NSKeyedUnarchiver(forReadingFrom: receipt.systemFields)
            decoder.requiresSecureCoding = true
            defer { decoder.finishDecoding() }
            if let saved = CKRecord(coder: decoder), saved.recordID == id {
                record = saved
            } else {
                record = CKRecord(recordType: Self.recordType, recordID: id)
            }
        } else {
            record = CKRecord(recordType: Self.recordType, recordID: id)
        }
        guard let engine, let upload = uploads[ObjectIdentifier(engine)] else { throw LibraryDisk.Failure.missing }
        let directory = upload.directory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(component: "item.json")
        try payload.write(to: file)
        let attachments = try item.attachments.enumerated().map { offset, attachment in
            let destination = directory.appending(component: "attachment-\(offset)")
            try manager.linkItem(at: disk.attachmentURL(attachment), to: destination)
            return CKAsset(fileURL: destination)
        }
        record["version"] = version
        record["payload"] = CKAsset(fileURL: file)
        record["attachments"] = attachments.isEmpty ? nil : attachments
        uploads[ObjectIdentifier(engine)]?.noteStatesByVersion[version] = CloudNoteMergeBase(item)
        return record
    }

    private func validatedPayload(for record: CKRecord) throws -> (item: CloudLibraryItem, version: String) {
        guard record.recordType == Self.recordType else { throw DownloadFailure.wrongRecordType }
        guard let version: String = record["version"],
              let asset: CKAsset = record["payload"], let url = asset.fileURL else {
            throw DownloadFailure.missingPayload
        }
        let payload = try Data(contentsOf: url)
        guard CloudLibraryItem.version(of: payload) == version else { throw DownloadFailure.invalidChecksum }
        let item = try JSONDecoder().decode(CloudLibraryItem.self, from: payload)
        guard recordID(for: item) == record.recordID else { throw DownloadFailure.invalidIdentity }
        return (item, version)
    }

    private func installDownload(_ record: CKRecord, item: CloudLibraryItem, version: String,
                                 protectionKey: Data? = nil, expectedLocalRevision: Int? = nil) throws {
        let name = record.recordID.recordName
        let assets: [CKAsset] = record["attachments"] ?? []
        guard assets.count == item.attachments.count, assets.allSatisfy({ $0.fileURL != nil }) else {
            throw DownloadFailure.missingAssets
        }
        try disk.mergeFromCloud(item, previousVersion: state.receipts[name]?.version, files: assets.compactMap(\.fileURL),
                                previousNoteState: state.receipts[name]?.noteState,
                                protectionKey: protectionKey, sourceRecordVersion: version,
                                expectedLocalRevision: expectedLocalRevision)
        remember(record, decodedItem: item)
        state.failedDownloads.remove(name)
        state.protectionConflicts?[name] = nil
        conflicts.remove(name)
        Self.log.info("CloudKit accepted download of \(name, privacy: .private(mask: .hash))")
    }

    private func receive(_ record: CKRecord) {
        let id = record.recordID
        guard manages(id) else { return }
        let name = id.recordName
        do {
            let (item, version) = try validatedPayload(for: record)
            try installDownload(record, item: item, version: version)
        } catch {
            state.failedDownloads.insert(name)
            if let conflict = error as? CloudNoteMergeConflict {
                conflicts.insert(name)
                if conflict == .protectionChanged, let version: String = record["version"] {
                    var protectionConflicts = state.protectionConflicts ?? [:]
                    protectionConflicts[name] = version
                    state.protectionConflicts = protectionConflicts
                }
            }
            if let failure = error as? DownloadFailure {
                Self.log.error("CloudKit download of \(name, privacy: .private(mask: .hash)) rejected: \(String(describing: failure), privacy: .public)")
            } else {
                Self.log.error("Cannot install iCloud item \(name, privacy: .private(mask: .hash)): \(error.localizedDescription)")
            }
        }
    }

    private func retryDownloads(using syncEngine: CKSyncEngine) async {
        guard !retryingDownloads, !state.failedDownloads.isEmpty else { return }
        retryingDownloads = true
        defer { retryingDownloads = false }
        for name in state.failedDownloads {
            let id = recordID(name)
            do {
                let record = try await syncEngine.database.record(for: id)
                guard engine === syncEngine, defaults.bool(forKey: Self.preference) else { return }
                receive(record)
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                guard engine === syncEngine, defaults.bool(forKey: Self.preference) else { return }
                state.receipts[name] = nil
                state.failedDownloads.remove(name)
                state.protectionConflicts?[name] = nil
                conflicts.remove(name)
                if error.code == .zoneNotFound, let missingZone = managedZone(for: id.zoneID) {
                    scheduleZoneCreation(missingZone, using: syncEngine)
                }
            } catch {
                Self.log.debug("CloudKit download deferred: \(error.localizedDescription)")
            }
        }
        saveState()
        await didDownload()
        queueLocalChanges()
    }

    private func remember(_ record: CKRecord, decodedItem: CloudLibraryItem? = nil) {
        guard let version: String = record["version"] else { return }
        let name = record.recordID.recordName
        let savedNoteState = engine.flatMap { uploads[ObjectIdentifier($0)]?.noteStatesByVersion[version] }
        let oldReceipt = state.receipts[name]
        let noteState = decodedItem.flatMap { CloudNoteMergeBase($0) } ?? savedNoteState
            ?? (oldReceipt?.version == version ? oldReceipt?.noteState : nil)
        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: encoder)
        encoder.finishEncoding()
        state.receipts[name] = Receipt(version: version, systemFields: encoder.encodedData, noteState: noteState)
    }

    private func scheduleZoneCreation(_ zone: CKRecordZone, using syncEngine: CKSyncEngine) {
        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
    }

    private func managedZone(for id: CKRecordZone.ID) -> CKRecordZone? {
        if id == zone.zoneID { return zone }
        if id == presentationZone.zoneID { return presentationZone }
        return nil
    }

    private func manages(_ id: CKRecord.ID) -> Bool {
        id == recordID(id.recordName)
    }

    private func recordID(for item: CloudLibraryItem) -> CKRecord.ID {
        CKRecord.ID(recordName: item.recordName, zoneID: item.usesPresentationZone ? presentationZone.zoneID : zone.zoneID)
    }

    private func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: CloudLibraryItem.isPresentationRecord(named: name) ? presentationZone.zoneID : zone.zoneID)
    }

    private func persist() throws {
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }

    private func saveState() {
        do { try persist() }
        catch { Self.log.error("Cannot save iCloud sync state: \(error.localizedDescription)") }
    }
}
