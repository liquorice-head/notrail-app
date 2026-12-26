import CoreSpotlight
import CryptoKit
import Foundation
import ImageIO
import LocalAuthentication
import NotesCore
import Observation
import OSLog
import Security
import UniformTypeIdentifiers

enum NoteOrganizationAction {
    enum PinScope {
        case library, folder(UUID)
    }

    case lifecycle(Note.LifecycleAction)
    case move(UUID)
    case pin(PinScope, Bool)
}

@MainActor @Observable
final class LibraryModel {
    let disk: LibraryDisk
    let suggestions: LibrarySuggestions
    let automaticBackup: AutomaticLibraryBackup
    private let shareInbox: ShareInbox?
    private(set) var snapshot = LibrarySnapshot()
    private(set) var ready = false
    var error: String?
    var spotlightNote: UUID?
    var tripNavigation: TripNavigationLink?
    var voiceBusy = Set<UUID>()
    var voiceStatus: [UUID: String] = [:]
    var voiceCapture: VoiceCaptureSession?
    var meetingCapture: MeetingRecordingSession?
    var voiceRecordingToReveal: UUID?
    var voiceRecordingTranscriptStatus: [NoteVoiceRecordingID: VoiceRecordingTranscriptStatus] = [:]
    var meetingProgress: [NoteVoiceRecordingID: (part: Int, count: Int)] = [:]
    @ObservationIgnored var meetingJobs: [NoteVoiceRecordingID: Task<MeetingAnalysis, Error>] = [:]
    @ObservationIgnored private(set) var activityEdit: (id: UUID, before: NoteEditHistory.Text, after: NoteEditHistory.Text)?
    var voiceRecordingInsertion: NoteEditHistory.RecordingInsertion?
    var tripDayDrafts: [TripDayDraft.ID: TripDayDraft] = [:]
    private var pending = Set<UUID>()
    private var saveTasks: [UUID: Task<Void, Never>] = [:]
    private var openNotes: [UUID: OpenNote] = [:]
    @ObservationIgnored private var unlocking: [UUID: UUID] = [:]
    // If saving fails during a lock, keep the draft out of the visible editor.
    // It can be retried after the original credentials have been verified.
    @ObservationIgnored private var lockedDrafts: [UUID: Note] = [:]
    private var cloudProtectionConflicts: Set<UUID> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var shareImportError: String?
    @ObservationIgnored private var publishedShareCatalog: ShareInbox.Catalog?
    private static let shareLog = Logger(subsystem: "com.liquorice.notesprototype", category: "ShareExtension")
    @ObservationIgnored private let allowsCloudSync: Bool
    @ObservationIgnored private let checklistNotifications: ChecklistReminderNotifications?
    @ObservationIgnored var publishCloudWidgets: (@MainActor () async -> Void)?
    @ObservationIgnored private lazy var cloud: CloudLibrary? = {
        guard allowsCloudSync else { return nil }
        return CloudLibrary(disk: disk) { [weak self] in
            guard let self else { return }
            await self.load()
            await self.refresh()
            if self.ready {
                await self.publishCloudWidgets?()
                await self.finishChecklistReminderNotificationChanges()
                await self.indexTask?.value
            }
            await self.refreshCloudProtectionConflicts()
        }
    }()
    @ObservationIgnored private var cloudScan: Task<Void, Never>?
    #if os(macOS)
    @ObservationIgnored private var diskChanges: MacLibraryChanges?
    @ObservationIgnored private var diskChangeTask: Task<Void, Never>?
    #endif
    @ObservationIgnored private var searchIndex = NoteSearchIndex()

    private struct OpenNote {
        var note: Note
        let key: Data
        let salt: Data
    }

    init(disk: LibraryDisk = LibraryDisk(root: LibraryDisk.defaultRoot()), shareInbox: ShareInbox? = nil,
         allowsCloudSync: Bool = false, allowsChecklistNotifications: Bool = false,
         checklistNotificationReportURL: URL? = nil) {
        self.disk = disk
        suggestions = LibrarySuggestions(disk: disk)
        automaticBackup = AutomaticLibraryBackup(disk: disk)
        self.shareInbox = shareInbox
        self.allowsCloudSync = allowsCloudSync
        checklistNotifications = allowsChecklistNotifications
            ? ChecklistReminderNotifications(reportURL: checklistNotificationReportURL) : nil
    }

    func startChecklistReminderNotifications() {
        checklistNotifications?.start { [weak self] id in
            guard let self, !ready || record(id).map({ $0.isActive && $0.sealed == nil }) == true else { return }
            spotlightNote = id
        }
    }

    func requestChecklistReminderNotifications(for id: UUID) async -> Bool {
        flush(id)
        guard !pending.contains(id), let note = record(id), note.isActive, note.sealed == nil,
              ChecklistReminder.mayExist(in: note.body), let checklistNotifications else { return false }
        return await checklistNotifications.requestAuthorization()
    }

    func reconcileChecklistReminderNotifications() {
        if ready { checklistNotifications?.reconcile() }
    }

    var isReconcilingChecklistReminderNotifications: Bool { checklistNotifications?.isReconciling == true }

    func finishChecklistReminderNotificationChanges() async {
        await checklistNotifications?.waitForReconciliation()
    }

    #if os(iOS)
    func finishChecklistReminderNotificationChangesInBackground() {
        guard let checklistNotifications else { return }
        flushAll()
        guard checklistNotifications.isReconciling else { return }
        CloudSyncBackground.run(name: "Update checklist reminders") {
            await checklistNotifications.waitForReconciliation()
        }
    }
    #endif

    func startCloudSync(fetch: Bool = false) {
        guard let cloud else { return }
        Task {
            if UserDefaults.standard.bool(forKey: CloudLibrary.preference) { await load() }
            await cloud.activate(fetch: fetch)
            await refreshCloudProtectionConflicts()
        }
    }

    func cloudSyncStatus() async -> CloudSyncStatus {
        await cloud?.status() ?? CloudSyncStatus()
    }

    func retryCloudSync() async {
        await cloud?.retrySync()
        await refreshCloudProtectionConflicts()
    }

    private func refreshCloudProtectionConflicts() async {
        cloudProtectionConflicts = await cloud?.status().protectionConflicts ?? []
    }

    func hasCloudProtectionConflict(_ id: UUID) -> Bool {
        return cloudProtectionConflicts.contains(id)
    }

    private func queueCloudChanges() {
        guard UserDefaults.standard.bool(forKey: CloudLibrary.preference), let cloud else { return }
        cloudScan?.cancel()
        cloudScan = Task {
            guard !Task.isCancelled else { return }
            await cloud.localChangesDidSave()
        }
    }

    func finishCloudSyncInBackground() {
        guard UserDefaults.standard.bool(forKey: CloudLibrary.preference), let cloud else { return }
        CloudSyncBackground.run { await cloud.sendNow() }
    }

    func load() async {
        guard !ready else { return }
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { await loadLocalLibrary() }
        loadTask = task
        await task.value
    }

    private func loadLocalLibrary() async {
        defer { loadTask = nil }
        do {
            let disk = disk
            let shareInbox = shareInbox
            let includeSamples = !allowsCloudSync
            var (loaded, shareError) = try await Task.detached(priority: .userInitiated) {
                try disk.seedIfNeeded(includeSamples: includeSamples)
                return try Self.readLibrary(disk, inbox: shareInbox)
            }.value
            showShareImportError(shareError)
            // Settings can change the appearance while a Mac window is opening.
            loaded.appearance = snapshot.appearance ?? loaded.appearance
            // Do not upload defaults from a fresh installation over cloud choices.
            if loaded.appearance == nil, !loaded.damagedRecordPaths.contains("appearance.json") {
                let defaults = UserDefaults.standard
                let theme = defaults.string(forKey: AppTheme.preference) ?? "system"
                let accent = defaults.string(forKey: "accent") ?? "system"
                if theme != "system" || accent != "system" {
                    var migrated = LibraryAppearance()
                    migrated.theme = theme
                    migrated.accent = accent
                    do { loaded.appearance = try disk.migrateAppearance(migrated) }
                    catch { self.error = AppLocalization.message(for: error) }
                }
            }
            showLibraryDamage(loaded)
            snapshot = loaded
            suggestions.replaceNotes(loaded.notes)
            ready = true
            refreshNoteActivities()
            Task {
                await MeetingRecovery.restore(in: self)
                await resumeMeetingTranscriptions()
            }
            checklistNotifications?.replaceNotes(with: loaded.notes)
            #if os(macOS)
            if allowsCloudSync {
                diskChanges = MacLibraryChanges(disk: disk) { [weak self] in
                    self?.scheduleExternalLibraryRefresh()
                }
            }
            #endif
            publishShareFolders()
            prepareStartupSearch(loaded.notes)
            indexNotes(loaded.notes)
            queueCloudChanges()
        } catch {
            self.error = AppLocalization.message(for: error)
        }
    }

    #if os(macOS)
    private func scheduleExternalLibraryRefresh() {
        guard diskChangeTask == nil else { return }
        diskChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            diskChangeTask = nil
            await refresh(queueUnchangedCloudItems: true)
        }
    }
    #endif

    private func prepareStartupSearch(_ notes: [Note]) {
        let stamp = generation
        Task(priority: .utility) { [weak self] in
            let prepared = await Task.detached(priority: .utility) { NoteSearchIndex(notes: notes) }.value
            guard let self, generation == stamp else { return }
            searchIndex = prepared
        }
    }

    func refresh(queueUnchangedCloudItems: Bool = false) async {
        if !ready { await loadTask?.value }
        guard ready else { return }
        let disk = disk
        let shareInbox = shareInbox
        let stamp = generation
        let currentSearch = searchIndex
        do {
            let (fresh, shareError, preparedSearch) = try await Task.detached(priority: .utility) {
                let (fresh, shareError) = try Self.readLibrary(disk, inbox: shareInbox)
                var preparedSearch = currentSearch
                preparedSearch.prepare(fresh.notes)
                return (fresh, shareError, preparedSearch)
            }.value
            showShareImportError(shareError)
            guard generation == stamp else { return }
            showLibraryDamage(fresh)
            checklistNotifications?.replaceNotes(with: fresh.notes)
            if snapshot == fresh {
                refreshNoteActivities()
                searchIndex = preparedSearch
                publishShareFolders()
                // An externally restored file can unblock an upload without changing metadata.
                if queueUnchangedCloudItems { queueCloudChanges() }
                return
            }
            let current = Dictionary(uniqueKeysWithValues: snapshot.notes.map { ($0.id, $0) })
            var merged = fresh.notes.map { note in pending.contains(note.id) ? current[note.id] ?? note : note }
            // A deletion can race a local edit. Keep its source until flush
            // has made a separate recoverable copy, even on a failed write.
            let loadedIDs = Set(fresh.notes.map(\.id))
            merged += snapshot.notes.filter { pending.contains($0.id) && !loadedIDs.contains($0.id) }
            let changed = merged.filter { $0.revision != current[$0.id]?.revision }
            let removed = Set(current.keys).subtracting(merged.map(\.id))
            let foldersChanged = snapshot.folders != fresh.folders
            var updated = fresh
            updated.notes = merged
            snapshot = updated
            refreshNoteActivities()
            suggestions.replaceNotes(merged)
            publishShareFolders()
            searchIndex = preparedSearch
            generation += 1
            for note in changed { openNotes[note.id] = nil }
            for id in removed {
                unlocking[id] = nil
                lockedDrafts[id] = nil
                openNotes[id] = nil
                saveTasks.removeValue(forKey: id)?.cancel()
                pending.remove(id)
                voiceStatus[id] = nil
                if !fresh.hasDamagedNoteRecord(id) { KeychainVault.remove(id) }
            }
            indexNotes(foldersChanged ? merged : changed, removing: removed)
            queueCloudChanges()
        } catch {
            self.error = AppLocalization.message(for: error)
        }
    }

    private nonisolated static func readLibrary(_ disk: LibraryDisk, inbox: ShareInbox?) throws -> (LibrarySnapshot, String?) {
        do { _ = try disk.ensureTripsFolder() }
        catch is DecodingError {
            // The snapshot will report the damaged record without replacing it.
        }
        do { _ = try disk.ensureMeetingsFolder() }
        catch is DecodingError {
            // Report damaged records through the same snapshot as the Trips folder.
        }
        var shareError: String?
        do { try inbox?.drain(into: disk) }
        catch { shareError = AppLocalization.message(for: error) }
        return (try disk.snapshot(), shareError)
    }

    private func showLibraryDamage(_ loaded: LibrarySnapshot) {
        guard !loaded.damagedRecordPaths.isEmpty, loaded.damagedRecordPaths != snapshot.damagedRecordPaths else { return }
        error = AppLocalization.text("Some library records could not be read. Notrail kept the original files.")
    }

    private func showShareImportError(_ message: String?) {
        if let message, message != shareImportError {
            error = AppLocalization.text("Couldn’t import the shared content. \(message)")
        }
        shareImportError = message
    }

    private func publishShareFolders() {
        guard let shareInbox else { return }
        let catalog = ShareInbox.Catalog(folders: snapshot.folders, defaultFolderID: snapshot.defaultSaveFolderID,
                                         notes: snapshot.notes)
        guard publishedShareCatalog != catalog else { return }
        do {
            try shareInbox.writeCatalog(catalog)
            publishedShareCatalog = catalog
        } catch {
            Self.shareLog.error("Could not publish the share destination catalog: \(error.localizedDescription, privacy: .private)")
        }
    }

    func record(_ id: UUID) -> Note? { snapshot.notes.first { $0.id == id } }
    func matchesSearch(_ note: Note, query: String) -> Bool { searchIndex.matches(note, query: query) }
    // A background launch may refresh an existing activity before a window exists.
    // This last observed system choice is device-local, never a synced preference.
    var activitySystemDark: Bool {
        get { UserDefaults.standard.bool(forKey: "activityLastSystemDark") }
        set {
            if newValue != activitySystemDark { UserDefaults.standard.set(newValue, forKey: "activityLastSystemDark") }
        }
    }

    var appearance: LibraryAppearance { snapshot.appearance ?? LibraryAppearance() }
    var defaultSaveFolderID: UUID? { snapshot.defaultSaveFolderID }

    func setDefaultSaveFolder(_ id: UUID) {
        do {
            try disk.setDefaultSaveFolder(id)
            snapshot.defaultSaveFolderID = id
            generation += 1
            publishShareFolders()
        } catch { self.error = AppLocalization.message(for: error) }
    }

    func updateAppearance(_ change: (inout LibraryAppearance) -> Void) {
        do {
            snapshot.appearance = try disk.updateAppearance(change)
            if #available(macOS 27.3, *), ready { TicketActivities.shared.enqueue(.refresh, library: self) }
            refreshNoteActivities()
            generation += 1
            queueCloudChanges()
        } catch { self.error = AppLocalization.message(for: error) }
    }
    func editableNote(_ id: UUID) -> Note? { openNotes[id]?.note ?? record(id) }
    func isUnlocked(_ id: UUID) -> Bool { openNotes[id] != nil }
    func hasBiometricsKey(_ id: UUID) -> Bool { KeychainVault.exists(id) }

    func createTrip(title: String, trip: Trip) throws -> UUID {
        let saved = try disk.createTrip(id: UUID(), title: title, trip: trip)
        recordTripSave(saved)
        return saved.id
    }

    func updateTrip(_ id: UUID, revision: Int, title: String? = nil, _ change: (inout Trip) throws -> Void) throws {
        do {
            recordTripSave(try disk.updateTrip(id, revision: revision, title: title, change))
        } catch LibraryDisk.Failure.conflict(let current) {
            recordTripSave(current)
            throw LibraryDisk.Failure.conflict(current)
        }
    }

    func attachToTrip(_ id: UUID, revision: Int, attachment: Attachment, file: URL,
                      change: @escaping @Sendable (inout Trip) throws -> Void) async throws {
        let disk = disk
        do {
            let saved = try await Task.detached(priority: .userInitiated) {
                try disk.attachToTrip(id, revision: revision, attachment: attachment, file: file, change)
            }.value
            recordTripSave(saved)
        } catch LibraryDisk.Failure.conflict(let current) {
            recordTripSave(current)
            throw LibraryDisk.Failure.conflict(current)
        }
    }

    func toggleTripBookingDocument(_ item: Trip.BookingDocumentItem, tripID: UUID) {
        guard let note = record(tripID), note.isActive else { return }
        do {
            var changed = false
            try updateTrip(tripID, revision: note.revision) { trip in
                guard let booking = trip.bookings.first(where: { $0.id == item.id }),
                      booking.attachmentID == item.attachmentID else {
                    throw TripItemEditError.itemUnavailable
                }
                let isCompleted = booking.completedDocumentAttachmentID == item.attachmentID
                guard isCompleted == item.isCompleted else { return }
                changed = trip.setBookingDocumentCompleted(item.id, attachmentID: item.attachmentID,
                                                           isCompleted: !isCompleted)
            }
            if changed { AppHaptics.play(.selection) }
        } catch {
            self.error = AppLocalization.message(for: error)
        }
    }

    func saveTripDay(_ draft: TripDayDraft, moving item: UUID? = nil, to date: String? = nil) async throws {
        let id = draft.id
        let day = draft.day
        let references = day.referencedAttachmentIDs
        let files = draft.files.filter { references.contains($0.attachment.id) }
        guard let current = record(id.trip), current.trip != nil else { throw CocoaError(.fileNoSuchFile) }
        let base = draft.base
        let update: @Sendable (inout Trip) throws -> Void = { trip in
            guard trip.saveEditedDay(day, replacing: base, at: id.location, moving: item, to: date) else {
                throw TripDaySaveError.dayChanged
            }
        }
        if files.isEmpty {
            try updateTrip(id.trip, revision: current.revision, update)
            return
        }
        let disk = disk
        do {
            let saved = try await Task.detached(priority: .userInitiated) {
                try disk.attachToTrip(id.trip, revision: current.revision,
                                      attachments: files.map { ($0.attachment, $0.document.url) }, update)
            }.value
            recordTripSave(saved)
        } catch LibraryDisk.Failure.conflict(let current) {
            recordTripSave(current)
            throw LibraryDisk.Failure.conflict(current)
        }
    }

    private enum TripDaySaveError: LocalizedError {
        case dayChanged

        var errorDescription: String? {
            AppLocalization.text("This checklist changed while you were editing. Your draft is still open.")
        }
    }

    private func recordTripSave(_ note: Note) {
        guard record(note.id).map({ $0.revision <= note.revision }) ?? true else { return }
        put(note)
        indexNote(note)
    }

    @discardableResult
    func newNote(folder: UUID?, tags: [String] = [], recording: Attachment? = nil, language: String? = nil) -> UUID? {
        do {
            var note = Note(title: "", folderID: folder)
            note.tags = tags
            if let recording, let language {
                note.title = VoiceDraftTitle.localized
                note.attachments = [recording]
                note.voice = VoiceDraft(attachmentID: recording.id, language: language)
            }
            let saved = try disk.saveNewNote(note)
            put(saved)
            if recording != nil || !tags.isEmpty { indexNote(saved) }
            return saved.id
        } catch {
            self.error = AppLocalization.message(for: error)
            return nil
        }
    }

    @discardableResult
    func duplicateNote(_ id: UUID) -> UUID? {
        flush(id)
        guard !pending.contains(id), let source = record(id),
              source.sealed == nil || isUnlocked(id) else { return nil }
        do {
            let saved = try disk.duplicateNote(id, key: openNotes[id]?.key)
            if let open = openNotes[id] {
                let decrypted = try Vault.open(saved, key: open.key)
                openNotes[saved.id] = OpenNote(note: decrypted, key: open.key, salt: open.salt)
            }
            put(saved)
            indexNote(saved)
            return saved.id
        } catch {
            self.error = AppLocalization.message(for: error)
            return nil
        }
    }

    func edit(_ id: UUID, refreshFrontMatterDates: Bool = true, _ change: (inout Note) -> Void) {
        guard var note = record(id), note.trashedAt == nil else { return }
        if var open = openNotes[id] {
            let previous = open.note
            change(&open.note)
            if refreshFrontMatterDates { open.note.refreshFrontMatterDates(after: previous) }
            openNotes[id] = open
        } else if note.sealed == nil {
            let previous = note
            change(&note)
            if refreshFrontMatterDates { note.refreshFrontMatterDates(after: previous) }
            put(note, saved: false)
        } else {
            return
        }
        pending.insert(id)
        // Save continuously during typing, at most every 250 ms. A trailing-only
        // debounce can otherwise keep an entire long edit out of the cloud.
        guard saveTasks[id] == nil else { return }
        saveTasks[id] = Task {
            do {
                try await Task.sleep(for: .milliseconds(250))
                flush(id)
            } catch is CancellationError {}
            catch { self.error = AppLocalization.message(for: error) }
        }
    }

    /// Save exactly one validated voice operation before reporting success to the capture panel.
    func applyVoiceCommand(_ command: VoiceCommand, folder: UUID?, attachment: Attachment?,
                           transcript: String, language: String, operationID: UUID? = nil) throws -> UUID? {
        // The receipt is saved in the same record as the mutation. Recovery after a
        // process kill must not append the same paragraph or kanban card again.
        if let operationID, let result = voiceOperationResult(operationID) {
            return command.kind == .create_folder ? nil : result
        }
        if let id = command.noteID {
            flush(id)
            guard !pending.contains(id) else { throw VoiceCommand.Failure.invalidTarget }
        }
        switch try command.mutation(in: snapshot, defaultFolder: folder) {
        case .note(var note):
            if let operationID { note.voiceOperationIDs = (note.voiceOperationIDs ?? []) + [operationID] }
            if command.kind == .create_board { note.board = Board(localizedIn: AppLocalization.locale) }
            if command.kind == .create_note, let attachment {
                note.attachments.append(attachment)
                var draft = VoiceDraft(attachmentID: attachment.id, language: language)
                draft.transcript = transcript.isEmpty ? nil : transcript
                let formatted = command.blocks?.isEmpty == false || note.body != transcript
                draft.stage = transcript.isEmpty ? .recorded : formatted ? .formatted : .transcribed
                if transcript.isEmpty { note.title = VoiceDraftTitle.localized; note.body = "" }
                note.voice = draft
            }
            // A named destination was validated by the command and must stay explicit.
            let saved = if command.kind == .create_note, command.folderID == nil {
                try disk.saveNewNote(note)
            } else {
                try disk.save(note)
            }
            put(saved)
            indexNote(saved)
            return saved.id
        case .folder(var folder):
            if let operationID { folder.voiceOperationIDs = (folder.voiceOperationIDs ?? []) + [operationID] }
            putFolder(try disk.save(folder))
            return nil
        }
    }

    func voiceOperationResult(_ id: UUID) -> UUID? {
        snapshot.notes.first { $0.voiceOperationIDs?.contains(id) == true }?.id
            ?? snapshot.folders.first { $0.voiceOperationIDs?.contains(id) == true }?.id
    }

    func attachVoiceRecording(_ job: VoiceCaptureJob, audio: URL) throws -> UUID {
        guard let id = job.noteID else { throw VoiceFailure.saving }
        flush(id)
        guard !pending.contains(id) else { throw VoiceFailure.saving }
        let (saved, previous) = try disk.attachVoiceRecording(job, audio: audio)
        if let previous, let attachment = NoteAttachmentRemoval(snapshotOf: saved, id: job.attachment.id) {
            voiceRecordingInsertion = .init(noteID: id, before: .init(previous), after: .init(saved), attachment: attachment)
        }
        put(saved)
        indexNote(saved)
        return saved.id
    }

    func saveMeetingRecording(id: UUID, title: String, audio: URL, language: String, body: String = "") throws -> UUID {
        flush(id)
        guard !pending.contains(id) else { throw VoiceFailure.saving }
        let note = try disk.saveMeetingRecording(id: id, title: title, audio: audio, transcript: nil,
                                                 language: language, body: body)
        if !snapshot.folders.contains(where: \.isMeetings) { putFolder(try disk.ensureMeetingsFolder()) }
        if record(id) != note {
            put(note)
            indexNote(note)
        }
        return note.id
    }

    @discardableResult
    func saveMeetingResult(_ analysis: MeetingAnalysis, replacing draft: VoiceDraft, noteID: UUID,
                           preservingEdits: Bool = true) throws -> VoiceDraft {
        flush(noteID)
        guard !pending.contains(noteID),
              let saved = try disk.saveMeetingAnalysis(analysis, replacing: draft, noteID: noteID,
                                                       preservingEdits: preservingEdits),
              let updated = saved.voiceRecordings?.first(where: { $0.attachmentID == draft.attachmentID }) else {
            throw VoiceFailure.saving
        }
        put(saved)
        indexNote(saved)
        return updated
    }

    func editMeeting(_ id: NoteVoiceRecordingID, change: (inout MeetingAnalysis) -> Void) {
        guard voiceRecordingTranscriptStatus[id] != .transcribing,
              let draft = record(id.note)?.voiceRecordings?.first(where: { $0.attachmentID == id.attachment }),
              var analysis = draft.meetingAnalysis else { return }
        change(&analysis)
        guard analysis != draft.meetingAnalysis else { return }
        do {
            try saveMeetingResult(analysis, replacing: draft, noteID: id.note, preservingEdits: false)
        } catch {
            self.error = AppLocalization.message(for: VoiceFailure.saving)
        }
    }

    func saveVoiceRecordingTranscript(_ transcript: String, attachmentID: UUID, noteID: UUID) throws {
        flush(noteID)
        guard !pending.contains(noteID) else { throw VoiceFailure.saving }
        guard let saved = try disk.saveVoiceRecordingTranscript(transcript, attachmentID: attachmentID,
                                                                noteID: noteID) else { return }
        put(saved)
        indexNote(saved)
    }

    func flush(_ id: UUID) {
        saveTasks[id]?.cancel()
        saveTasks[id] = nil
        guard pending.contains(id), lockedDrafts[id] == nil, let record = record(id) else { return }
        do {
            if var open = openNotes[id] {
                let envelope = try Vault.seal(disk.sealingPayload(for: open.note), salt: open.salt, key: open.key)
                let saved = try disk.save(Vault.lockedRecord(from: record, envelope: envelope))
                open.note.revision = saved.revision
                open.note.modified = saved.modified
                openNotes[id] = open
                lockedDrafts[id] = nil
                put(saved)
                indexNote(saved)
            } else {
                let saved = try disk.save(record, refreshFrontMatterDates: false)
                put(saved)
                indexNote(saved)
            }
            pending.remove(id)
        } catch LibraryDisk.Failure.conflict(let newer) {
            recoverPendingEdit(record, replacing: newer)
        } catch LibraryDisk.Failure.missing {
            recoverPendingEdit(record, replacing: nil)
        } catch {
            self.error = AppLocalization.message(for: error)
        }
    }

    private func recoverPendingEdit(_ record: Note, replacing newer: Note?) {
        let id = record.id
        do {
            let draft = openNotes[id]
            guard record.sealed == nil || draft != nil else { throw Vault.Failure.keyUnavailable }
            var copy = draft?.note ?? record
            copy.id = UUID()
            copy.revision = 0
            copy.voiceOperationIDs = nil
            copy.encryptedConflicts = nil
            copy.folderID = newer?.folderID
            copy.pinned = false
            copy.folderPinID = nil
            copy.lastOpened = nil
            copy.title = AppLocalization.text("\(copy.displayTitle(in: AppLocalization.locale)) — local copy")
            if let archived = newer?.archivedAt { copy.apply(.archive, at: archived) }
            if let trashed = newer?.trashedAt { copy.apply(.trash, at: trashed) }
            if let draft {
                // The existing envelope is bound to the old identity.
                let envelope = try Vault.seal(disk.sealingPayload(for: copy), salt: draft.salt, key: draft.key)
                copy = Vault.lockedRecord(from: copy, envelope: envelope)
            }
            let (saved, missingFiles) = try disk.saveRecoveredDraft(copy)
            pending.remove(id)
            openNotes[id] = nil
            lockedDrafts[id] = nil
            unlocking[id] = nil
            put(saved)
            indexNote(saved)
            if let newer {
                put(newer, saved: false)
                indexNote(newer)
            } else {
                snapshot.notes.removeAll { $0.id == id }
                searchIndex.remove(id)
                suggestions.replaceNotes(snapshot.notes)
                checklistNotifications?.replaceNotes(with: snapshot.notes)
                indexNotes([], removing: [id])
            }
            self.error = !missingFiles
                ? AppLocalization.text("The note changed outside the editor. Your text was saved in a local copy.")
                : AppLocalization.text("Your text was saved in a local copy. Some files were no longer available.")
        } catch { self.error = AppLocalization.message(for: error) }
    }

    /// Persist one text checkpoint when the user leaves an editor, after the
    /// latest autosave has reached disk. Protected history stays encrypted.
    func checkpointOnClose(_ id: UUID) {
        flush(id)
        guard !pending.contains(id), let stored = record(id), stored.trashedAt == nil else { return }
        do {
            if var open = openNotes[id] {
                guard open.note.checkpoint() else { return }
                let envelope = try Vault.seal(disk.sealingPayload(for: open.note), salt: open.salt, key: open.key)
                let saved = try disk.saveCheckpoint(Vault.lockedRecord(from: stored, envelope: envelope))
                open.note.revision = saved.revision
                openNotes[id] = open
                put(saved)
            } else {
                var note = stored
                guard note.checkpoint() else { return }
                put(try disk.saveCheckpoint(note))
            }
        } catch { self.error = AppLocalization.message(for: error) }
    }

    @discardableResult
    func restoreVersion(of id: UUID, versionID: UUID) -> UUID? {
        checkpointOnClose(id)
        guard !pending.contains(id), let stored = record(id),
              stored.sealed == nil || openNotes[id] != nil else { return nil }
        do {
            let saved = try disk.restoreVersion(of: id, versionID: versionID, key: openNotes[id]?.key,
                                                titleSuffix: AppLocalization.text(" — restored"))
            put(saved)
            indexNote(saved)
            return saved.id
        } catch {
            self.error = AppLocalization.message(for: error)
            return nil
        }
    }

    func flushAll() {
        for id in Array(pending) { flush(id) }
    }

    func prepareBackupExport() -> Bool {
        flushAll()
        return ready && pending.isEmpty
    }

    func prepareForTermination() -> Bool {
        flushAll()
        relockAll()
        // Keep the window open if a disk error left unsaved text in memory.
        return pending.isEmpty
    }

    /// Preserve an edit started before a remote revision arrived, without
    /// silently replacing that revision or exposing an unlocked private note.
    func recoverTextEdit(_ body: String, for id: UUID, frontMatter: NoteFrontMatterEdit? = nil) {
        guard var recovered = editableNote(id), recovered.sealed == nil, recovered.board == nil else { return }
        do {
            recovered.id = UUID()
            recovered.revision = 0
            recovered.body = body
            if let frontMatter {
                recovered.hiddenFrontMatterDates = frontMatter.hiddenDates
                recovered.automaticFrontMatterUpdated = frontMatter.automaticUpdated
                recovered.hasIncompleteFrontMatter = frontMatter.incomplete
            }
            recovered.title = AppLocalization.text("\(recovered.displayTitle(in: AppLocalization.locale)) — local copy")
            let saved: Note
            if let open = openNotes[id] {
                let envelope = try Vault.seal(disk.sealingPayload(for: recovered), salt: open.salt, key: open.key)
                saved = try disk.save(Vault.lockedRecord(from: recovered, envelope: envelope))
            } else { saved = try disk.save(recovered) }
            put(saved)
            indexNote(saved)
            error = AppLocalization.text("The note changed outside the editor. Your text was saved in a local copy.")
        } catch { self.error = AppLocalization.message(for: error) }
    }

    func updateLifecycle(_ id: UUID, action: Note.LifecycleAction) -> Bool {
        organize([id], action: .lifecycle(action)).contains(id)
    }

    func organize(_ ids: Set<UUID>, action: NoteOrganizationAction) -> Set<UUID> {
        var completed = Set<UUID>()
        var indexed: [Note] = []
        var failure: String?
        let date = Date.now
        for id in ids {
            flush(id)
            guard !pending.contains(id), let previous = record(id) else {
                failure = failure ?? error ?? AppLocalization.message(for: LibraryDisk.Failure.missing)
                continue
            }
            var note = previous
            switch action {
            case .lifecycle(let lifecycle):
                note.apply(lifecycle, at: date)
            case .move(let folder):
                guard note.trashedAt == nil else {
                    failure = failure ?? AppLocalization.text("Restore the note from the trash first.")
                    continue
                }
                note.folderID = folder
            case .pin(let scope, let pinned):
                guard note.isActive else { continue }
                switch scope {
                case .library:
                    note.pinned = pinned
                case .folder(let folder):
                    guard note.folderID == folder else { continue }
                    note.folderPinID = pinned ? folder : nil
                }
            }
            if note == previous {
                completed.insert(id)
                continue
            }
            do {
                let saved = try disk.save(note)
                if case .pin = action, var open = openNotes[id], let unlocked = try? Vault.open(saved, key: open.key) {
                    open.note = unlocked
                    openNotes[id] = open
                } else {
                    openNotes[id] = nil
                }
                put(saved)
                indexed.append(saved)
                completed.insert(id)
            } catch LibraryDisk.Failure.conflict(let current) {
                openNotes[id] = nil
                put(current)
                indexed.append(current)
                failure = failure ?? AppLocalization.message(for: LibraryDisk.Failure.conflict(current))
            } catch {
                failure = failure ?? AppLocalization.message(for: error)
            }
        }
        indexNotes(indexed)
        if let failure {
            error = ids.count > 1
                ? AppLocalization.text("Couldn’t update \(ids.count - completed.count) of \(ids.count) notes. \(failure)")
                : failure
        }
        return completed
    }

    func markOpened(_ id: UUID) {
        guard var note = record(id), note.isActive else { return }
        let now = Date()
        note.lastOpened = now
        do {
            try disk.markOpened(id, at: now)
            put(note, saved: false)
            suggestions.recordOpen(note, at: now)
        } catch { self.error = AppLocalization.message(for: error) }
    }

    @discardableResult
    func saveFolder(_ folder: Folder) -> Bool {
        do {
            putFolder(try disk.save(folder, preservingParent: true))
            return true
        } catch {
            self.error = AppLocalization.message(for: error)
            return false
        }
    }

    func setFolderPinned(_ pinned: Bool, id: UUID) -> Bool {
        do {
            putFolder(try disk.setFolderPinned(pinned, id: id))
            return true
        } catch {
            self.error = AppLocalization.message(for: error)
            return false
        }
    }

    func deleteFolderPreservingContents(_ id: UUID) -> Bool {
        flushAll()
        // Keep unsaved edits in memory if a disk error prevented flushing them.
        guard pending.isEmpty else { return false }
        do {
            try disk.deleteFolderPreservingContents(id)
            let fresh = try disk.snapshot()
            for note in fresh.notes {
                guard var open = openNotes[note.id] else { continue }
                if note.sealed != nil, let decrypted = try? Vault.open(note, key: open.key) {
                    open.note = decrypted
                    openNotes[note.id] = open
                } else { openNotes[note.id] = nil }
            }
            let removed = Set(snapshot.notes.map(\.id)).subtracting(fresh.notes.map(\.id))
            for id in removed { openNotes[id] = nil }
            for id in removed { searchIndex.remove(id) }
            for note in fresh.notes where !note.isActive || note.sealed != nil { searchIndex.remove(note.id) }
            snapshot = fresh
            refreshNoteActivities()
            checklistNotifications?.replaceNotes(with: fresh.notes)
            suggestions.replaceNotes(fresh.notes)
            publishShareFolders()
            generation += 1
            indexNotes(fresh.notes, removing: removed)
            queueCloudChanges()
            return true
        } catch {
            self.error = AppLocalization.message(for: error)
            Task { await refresh() }
        }
        return false
    }

    func moveFolder(_ id: UUID, to parentID: UUID?) -> Bool {
        do {
            let moved = try disk.moveFolder(id, to: parentID)
            if snapshot.folders.first(where: { $0.id == id }) != moved { putFolder(moved) }
            return true
        } catch {
            self.error = AppLocalization.message(for: error)
            return false
        }
    }

    func moveFolder(_ id: UUID, relativeTo target: UUID, after: Bool) {
        do {
            let folders = try disk.moveFolder(id, relativeTo: target, after: after)
            guard folders != snapshot.folders else { return }
            snapshot.folders = folders
            publishShareFolders()
            generation += 1
            queueCloudChanges()
        } catch { self.error = AppLocalization.message(for: error) }
    }

    private func putFolder(_ folder: Folder) {
        if let index = snapshot.folders.firstIndex(where: { $0.id == folder.id }) {
            snapshot.folders[index] = folder
        } else {
            snapshot.folders.append(folder)
        }
        snapshot.folders.sort(by: Folder.orderedBefore)
        publishShareFolders()
        generation += 1
        indexNotes(snapshot.notes.filter { $0.folderID == folder.id })
        queueCloudChanges()
    }

    func importMarkdown(_ urls: [URL], folder: UUID?) async -> [UUID] {
        let disk = disk
        var imported: [UUID] = []
        for url in urls {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try MarkdownImport(disk: disk).importURL(url, folder: folder)
                }.value
                imported += result
            } catch { self.error = AppLocalization.message(for: error) }
        }
        await refresh()
        return imported
    }

    func attach(_ urls: [URL], to id: UUID) async {
        await attach(urls.map(NotePasteAttachment.file), to: id)
    }

    func attachPhoto(to id: UUID, load: () async throws -> Data?) async {
        do {
            guard let data = try await load(),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let identifier = CGImageSourceGetType(source),
                  let type = UTType(identifier as String), type.conforms(to: .image),
                  CGImageSourceGetCount(source) > 0 else {
                error = AppLocalization.text("Could not read the selected photo.")
                return
            }
            await attach([.image(data, type)], to: id)
        } catch {
            self.error = AppLocalization.message(for: error)
        }
    }

    func attach(_ items: [NotePasteAttachment], to id: UUID) async {
        for item in items {
            guard let note = record(id), note.trashedAt == nil, note.sealed == nil else { return }
            let saved = switch item {
            case .file(let url): await copyAttachment(url)
            case .image(let data, let type): await savePastedImage(data, type: type)
            }
            guard let attachment = saved else { continue }
            guard let current = record(id), current.trashedAt == nil, current.sealed == nil else {
                try? FileManager.default.removeItem(at: disk.attachmentURL(attachment))
                return
            }
            edit(id) { $0.attachments.append(attachment) }
            flush(id)
            await recognizeAttachmentText(attachment, in: id)
        }
    }

    func recognizeAttachmentText(_ attachment: Attachment, in id: UUID) async {
        guard UTType(attachment.type)?.conforms(to: .image) == true else { return }
        let file = disk.attachmentURL(attachment)
        let recognized = await Task.detached(priority: .utility) { ImageText.recognize(file) }.value
        guard let recognized, !recognized.isEmpty,
              editableNote(id)?.attachments.contains(where: { $0.id == attachment.id }) == true else { return }
        edit(id) { note in
            if let index = note.attachments.firstIndex(where: { $0.id == attachment.id }) {
                note.attachments[index].recognizedText = recognized
            }
        }
    }

    private func savePastedImage(_ data: Data, type: UTType) async -> Attachment? {
        let disk = disk
        let name = AppLocalization.text("Image") + "." + (type.preferredFilenameExtension ?? "image")
        let attachment = Attachment(name: name, type: type.identifier)
        do {
            try await Task.detached(priority: .userInitiated) { try disk.saveAttachment(data, as: attachment) }.value
            return attachment
        } catch {
            self.error = AppLocalization.message(for: error)
            return nil
        }
    }

    func copyAttachment(_ url: URL, name: String? = nil) async -> Attachment? {
        let disk = disk
        do {
            return try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let fileName = name ?? url.lastPathComponent
                let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ??
                    UTType(filenameExtension: url.pathExtension) ?? .data
                let attachment = Attachment(name: fileName, type: type.identifier)
                try disk.saveAttachment(url, as: attachment)
                return attachment
            }.value
        } catch {
            self.error = AppLocalization.message(for: error)
            return nil
        }
    }

    func protect(_ id: UUID, password: String, remember: Bool) async {
        guard !hasCloudProtectionConflict(id) else { return }
        flush(id)
        guard !pending.contains(id), let note = record(id), note.trashedAt == nil, note.sealed == nil else { return }
        do {
            let payload = try disk.sealingPayload(for: note)
            let (envelope, key) = try await Task.detached(priority: .userInitiated) {
                try Vault.create(payload, password: password)
            }.value
            guard !pending.contains(id), record(id) == note else {
                self.error = AppLocalization.text("The note changed. Save it before trying to lock it again.")
                return
            }
            let saved = try disk.save(Vault.lockedRecord(from: note, envelope: envelope), protecting: note)
            put(saved)
            indexNote(saved)
            if remember { try KeychainVault.save(key, for: id) }
        } catch { self.error = AppLocalization.message(for: error) }
    }

    func unlock(_ id: UUID, password: String?) async -> Bool {
        guard let note = record(id), note.trashedAt == nil, let envelope = note.sealed else { return false }
        let request = UUID()
        unlocking[id] = request
        defer { if unlocking[id] == request { unlocking[id] = nil } }
        do {
            let key: Data
            if let password {
                key = try await Task.detached(priority: .userInitiated) {
                    try Vault.derive(password: password, salt: envelope.salt)
                }.value
            } else {
                key = try await Task.detached(priority: .userInitiated) { try KeychainVault.read(id) }.value
            }
            let decrypted = try Vault.open(note, key: key)
            guard !Task.isCancelled, unlocking[id] == request,
                  record(id)?.revision == note.revision else { return false }
            let draft = try lockedDrafts[id].map { try Vault.open($0, key: key) }
            openNotes[id] = OpenNote(note: draft ?? decrypted, key: key, salt: envelope.salt)
            lockedDrafts[id] = nil
            if draft != nil { flush(id) }
            return true
        } catch {
            return false
        }
    }

    func closeLock(_ id: UUID) {
        unlocking[id] = nil
        flush(id)
        if let draft = openNotes[id], pending.contains(id) {
            do {
                let envelope = try Vault.seal(draft.note, salt: draft.salt, key: draft.key)
                lockedDrafts[id] = Vault.lockedRecord(from: draft.note, envelope: envelope)
            } catch {
                self.error = AppLocalization.message(for: error)
                return
            }
        }
        openNotes[id] = nil
    }

    func relockAll() {
        unlocking.removeAll()
        for id in Array(openNotes.keys) { closeLock(id) }
    }

    func resolveCloudProtectionConflict(_ id: UUID, password: String) async throws -> Bool {
        flush(id)
        guard !pending.contains(id), let cloud else { throw LibraryDisk.Failure.lockUnavailable }
        let request = UUID()
        unlocking[id] = request
        defer { if unlocking[id] == request { unlocking[id] = nil } }
        do {
            let (note, key) = try await cloud.resolveProtectionConflict(id, password: password)
            guard let envelope = note.sealed else { throw CloudLibrary.ProtectionRecoveryError.conflictChanged }
            let decrypted = try Vault.open(note, key: key)
            if !pending.contains(id), (try? disk.note(id).revision) == note.revision {
                put(note, saved: false)
                if !Task.isCancelled, unlocking[id] == request {
                    openNotes[id] = OpenNote(note: decrypted, key: key, salt: envelope.salt)
                } else {
                    openNotes[id] = nil
                }
                indexNote(note)
            } else {
                await refresh()
            }
            await refreshCloudProtectionConflicts()
            return true
        } catch CryptoKitError.authenticationFailure {
            return false
        } catch CloudLibrary.ProtectionRecoveryError.conflictChanged {
            await refreshCloudProtectionConflicts()
            throw CloudLibrary.ProtectionRecoveryError.conflictChanged
        }
    }

    func removeProtection(_ id: UUID, password: String) async throws -> Bool {
        guard !password.isEmpty else { return false }
        guard !hasCloudProtectionConflict(id) else { throw CloudLibrary.ProtectionRecoveryError.conflictChanged }
        flush(id)
        guard !pending.contains(id) else { throw LibraryDisk.Failure.lockUnavailable }
        guard isUnlocked(id), let note = record(id), let envelope = note.sealed else {
            throw LibraryDisk.Failure.missing
        }
        let decrypted: Note
        do {
            decrypted = try await Task.detached(priority: .userInitiated) {
                let key = try Vault.derive(password: password, salt: envelope.salt)
                return try Vault.open(note, key: key)
            }.value
        } catch CryptoKitError.authenticationFailure {
            return false
        }
        try Task.checkCancellation()
        guard isUnlocked(id), !pending.contains(id), record(id) == note else {
            throw LibraryDisk.Failure.conflict(note)
        }
        let saved = try disk.save(decrypted)
        openNotes[id] = nil
        KeychainVault.remove(id)
        put(saved)
        indexNote(saved)
        return true
    }

    func refreshNoteActivities(_ id: UUID? = nil) {
        guard ready, #available(macOS 27.3, *) else { return }
        if let id, !NoteActivities.shared.active.contains(where: { $0.noteID == id }) { return }
        NoteActivities.shared.enqueue(.refresh(id), library: self)
    }

    func hasPendingActivityEdit(_ id: UUID) -> Bool { pending.contains(id) }

    func savedActivityNote(_ id: UUID) -> Note? {
        guard !pending.contains(id), let note = record(id), note.isActive, note.sealed == nil else { return nil }
        return note
    }

    func completeActivityItem(_ id: UUID, row: Int, revision: Int) async {
        flush(id)
        guard let note = savedActivityNote(id),
              let changed = NoteActivitySource.completing(row, revision: revision, in: note,
                  legacySorting: UserDefaults.standard.object(forKey: "moveCompletedChecklistItems") as? Bool ?? true)
        else { return }
        do {
            // Save against the revision shown on screen. Never create a conflict copy for a late tap.
            let saved = try disk.save(changed)
            activityEdit = (id, .init(note), .init(saved))
            put(saved)
            indexNote(saved)
            await finishChecklistReminderNotificationChanges()
        } catch LibraryDisk.Failure.conflict, LibraryDisk.Failure.missing {
            await refresh()
        } catch { self.error = AppLocalization.message(for: error) }
    }

    private func put(_ note: Note, saved: Bool = true) {
        if !note.isActive || note.sealed != nil { searchIndex.remove(note.id) }
        if let index = snapshot.notes.firstIndex(where: { $0.id == note.id }) {
            snapshot.notes[index] = note
        } else {
            snapshot.notes.insert(note, at: 0)
        }
        suggestions.update(note)
        if note.trip != nil { publishShareFolders() }
        generation += 1
        if saved {
            if ready { checklistNotifications?.update(note) }
            if note.sealed != nil || !note.isActive, activityEdit?.id == note.id { activityEdit = nil }
            refreshNoteActivities(note.id)
            queueCloudChanges()
        }
    }

    private func indexNote(_ note: Note) { indexNotes([note]) }

    private func indexNotes(_ notes: [Note], removing removed: Set<UUID> = []) {
        guard !notes.isEmpty || !removed.isEmpty else { return }
        let folders = snapshot.folders
        let previous = indexTask
        let locale = AppLocalization.locale
        // Task(priority:) inherits MainActor here. Markdown parsing and preview
        // generation must not compete with typing after each autosave.
        indexTask = Task.detached(priority: .utility) {
            await previous?.value
            let index = CSSearchableIndex(name: "com.liquorice.notesprototype.notes")
            do {
                let visible = notes.filter { $0.isActive && $0.sealed == nil }
                let hiddenIDs = removed.map(\.uuidString) + notes.filter { !$0.isActive || $0.sealed != nil }.map { $0.id.uuidString }
                if !hiddenIDs.isEmpty { try await index.deleteSearchableItems(withIdentifiers: hiddenIDs) }
                for start in stride(from: 0, to: visible.count, by: 100) {
                    let items = visible[start..<min(start + 100, visible.count)].compactMap { note in
                        NoteSpotlight.item(for: note, title: note.displayTitle(in: locale),
                            fallbackDescription: note.preview(in: locale),
                            folder: folders.first { $0.id == note.folderID })
                    }
                    try await index.indexSearchableItems(items)
                }
            } catch {
                // The app's local search remains available independently of Spotlight.
            }
        }
    }
}

enum NoteDeviceUnlock {
    case faceID, touchID, deviceCredential

    static var available: Self? {
        let context = LAContext()
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) {
            switch context.biometryType {
            case .faceID: return .faceID
            case .touchID: return .touchID
            default: break
            }
        }
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? .deviceCredential : nil
    }

    var title: LocalizedStringResource {
        switch self {
        case .faceID: "Unlock with Face ID"
        case .touchID: "Unlock with Touch ID"
        case .deviceCredential:
            #if os(macOS)
            "Unlock with Mac Password"
            #else
            "Unlock with Device Passcode"
            #endif
        }
    }

    var systemImage: String {
        switch self {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .deviceCredential: "lock.open"
        }
    }
}

enum KeychainVault {
    private enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "Device authentication is unavailable. Use the note password." }
    }

    private static func query(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.liquorice.notesprototype.vault",
            kSecAttrAccount as String: id.uuidString,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    static func save(_ key: Data, for id: UUID) throws {
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .userPresence, nil) else { throw Failure.unavailable }
        var item = query(id)
        item[kSecAttrAccessControl as String] = control
        item[kSecValueData as String] = key
        remove(id)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
    }

    static func read(_ id: UUID) throws -> Data {
        var item = query(id)
        let context = LAContext()
        context.localizedReason = AppLocalization.text("Open a protected note")
        item[kSecUseAuthenticationContext as String] = context
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { throw Failure.unavailable }
        return data
    }

    static func exists(_ id: UUID) -> Bool {
        var item = query(id)
        let context = LAContext()
        context.interactionNotAllowed = true
        item[kSecUseAuthenticationContext as String] = context
        let status = SecItemCopyMatching(item as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func remove(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}
