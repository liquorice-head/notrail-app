import Darwin
import Foundation

public struct LibraryDisk: Sendable {
    public enum Failure: LocalizedError {
        case conflict(Note), missing, invalidFolder, folderNotEmpty, systemFolder, invalidTrip, lockUnavailable

        public var errorDescription: String? {
            switch self {
            case .conflict: "The note changed outside the editor."
            case .missing: "The item is missing from the library."
            case .invalidFolder: "A folder can’t be moved inside itself."
            case .folderNotEmpty: "Move notes and subfolders first."
            case .systemFolder: "This system folder can’t be changed."
            case .invalidTrip: "Check the trip’s dates, details, and attachments."
            case .lockUnavailable: "Couldn’t access the library."
            }
        }
    }

    public let root: URL
    private var notesDirectory: URL { root.appending(component: "Notes", directoryHint: .isDirectory) }
    private var foldersDirectory: URL { root.appending(component: "Folders", directoryHint: .isDirectory) }
    private var attachmentsDirectory: URL { root.appending(component: "Attachments", directoryHint: .isDirectory) }
    private var deletionsDirectory: URL { root.appending(component: "CloudDeletions", directoryHint: .isDirectory) }
    private var appearanceURL: URL { root.appending(component: "appearance.json") }
    private var defaultSaveFolderURL: URL { root.appending(component: "default-save-folder.json") }
    private var mcpWriteAccessURL: URL { root.appending(component: "mcp-write-access.json") }

    var cloudItemDirectories: [URL] {
        [notesDirectory, foldersDirectory, attachmentsDirectory, deletionsDirectory]
    }

    public init(root: URL) {
        self.root = root
    }

    public static func defaultRoot() -> URL {
        URL.applicationSupportDirectory.appending(path: "NotesPrototype/Library", directoryHint: .isDirectory)
    }

    public func allowsMCPWrites(whenUnset: Bool = false) -> Bool {
        do { return try readIfPresent(Bool.self, from: mcpWriteAccessURL) ?? whenUnset }
        catch { return false }
    }

    public func setMCPWriteAccess(_ allowed: Bool) throws {
        try withLock { try write(allowed, to: mcpWriteAccessURL) }
    }

    public func snapshot(now: Date = .now) throws -> LibrarySnapshot {
        try withLock { try readSnapshot(now: now) }
    }

    func withBackupSnapshot<T>(_ body: (LibrarySnapshot, [String: Data]) throws -> T) throws -> T {
        try withLock {
            let snapshot = try readSnapshot(now: .now)
            var damagedRecords: [String: Data] = [:]
            for path in snapshot.damagedRecordPaths {
                try Task.checkCancellation()
                damagedRecords[path] = try Data(contentsOf: root.appending(path: path))
            }
            return try body(snapshot, damagedRecords)
        }
    }

    private func readSnapshot(now: Date) throws -> LibrarySnapshot {
        do {
            var result = LibrarySnapshot()
            result.appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
            let folders = try provisionRootInbox()
            result.folders = folders.filter { !$0.isDeleted }.sorted(by: Folder.orderedBefore)
            result.defaultSaveFolderID = try configuredSaveFolder()?.id ?? Folder.inbox(in: nil).id
            let notes = try readNormalizedNotes(redirectingThrough: folders)
            result.notes = try purgeExpired(notes, now: now).sorted { $0.modified > $1.modified }
            return result
        } catch is DecodingError {
            return try readRecoverableSnapshot(now: now)
        }
    }

    /// A damaged record stays on disk. Avoid migrations and attachment pruning
    /// while the library cannot account for every record that might own a file.
    private func readRecoverableSnapshot(now: Date) throws -> LibrarySnapshot {
        var result = LibrarySnapshot()
        func available<T: Decodable>(_ type: T.Type, at url: URL, path: String) throws -> T? {
            do { return try readIfPresent(type, from: url) }
            catch is DecodingError {
                result.damagedRecordPaths.insert(path)
                return nil
            }
        }
        func records<T: Decodable>(_ type: T.Type, in directory: URL) throws -> [T] {
            try recordURLs(in: directory).compactMap {
                try available(type, at: $0, path: directory.lastPathComponent + "/" + $0.lastPathComponent)
            }
        }

        result.appearance = try available(LibraryAppearance.self, at: appearanceURL, path: appearanceURL.lastPathComponent)
        let configured = try available(UUID.self, at: defaultSaveFolderURL, path: defaultSaveFolderURL.lastPathComponent)
        result.folders = try records(Folder.self, in: foldersDirectory).filter { !$0.isDeleted && !$0.isRetiredInbox }
        result.notes = try records(Note.self, in: notesDirectory).compactMap { note -> Note? in
            guard note.expiresAt.map({ $0 > now }) ?? true else { return nil }
            var decoded = note
            CloudNoteCompatibility.restore(&decoded)
            return try normalizingTripPlacement(in: restoringInbox(in: decoded).note)
        }.sorted { $0.modified > $1.modified }

        let inbox = Folder.inbox(in: nil)
        if !result.folders.contains(where: { $0.id == inbox.id }) { result.folders.append(inbox) }
        if !result.folders.contains(where: \.isTrips),
           result.notes.contains(where: { $0.trip != nil }) ||
           result.damagedRecordPaths.contains("Folders/\(Folder.tripsID.uuidString).json") {
            result.folders.append(.trips)
        }
        result.folders.sort(by: Folder.orderedBefore)
        result.defaultSaveFolderID = result.folders.first { $0.id == configured && !$0.isTrips }?.id ?? inbox.id
        return result
    }

    public func note(_ id: UUID) throws -> Note {
        try withLock { try read(Note.self, from: record(id, in: notesDirectory)) }
    }

    /// The old app saves the decrypted payload when removing protection.
    /// Carry the Inbox placement there as well as on the locked record.
    public func sealingPayload(for note: Note) throws -> Note {
        try withLock { try projectingStoredInbox(in: note) }
    }

    public func setDefaultSaveFolder(_ id: UUID) throws {
        try withLock {
            guard let folder = try activeFolder(id), !folder.isTrips else { throw Failure.invalidFolder }
            try write(id, to: defaultSaveFolderURL)
        }
    }

    private func activeFolder(_ id: UUID) throws -> Folder? {
        let folder = try readIfPresent(Folder.self, from: record(id, in: foldersDirectory))
        guard let folder, !folder.isDeleted, !folder.isRetiredInbox else { return nil }
        return folder
    }

    private func configuredSaveFolder() throws -> Folder? {
        guard let id = try readIfPresent(UUID.self, from: defaultSaveFolderURL) else { return nil }
        if let active = try activeFolder(id), !active.isTrips { return active }
        guard let inbox = try readIfPresent(Folder.self, from: record(id, in: foldersDirectory)),
              inbox.isRetiredInbox, let parentID = inbox.parentID,
              let parent = try activeFolder(parentID) else { return nil }
        try write(parent.id, to: defaultSaveFolderURL)
        return parent
    }

    private func saveFolderID(_ explicitFolderID: UUID?) throws -> UUID {
        if let explicitFolderID {
            if let active = try activeFolder(explicitFolderID), !active.isTrips { return explicitFolderID }
            if let folder = try readIfPresent(Folder.self, from: record(explicitFolderID, in: foldersDirectory)),
               folder.isRetiredInbox, let destination = try folderDestination(afterRemoving: folder),
               try activeFolder(destination) != nil {
                return destination
            }
        }
        if let configured = try configuredSaveFolder() { return configured.id }
        return try ensureRootInbox().id
    }

    private func ensureRootInbox() throws -> Folder {
        let inbox = Folder.inbox(in: nil)
        let url = record(inbox.id, in: foldersDirectory)
        if let existing = try readIfPresent(Folder.self, from: url) {
            guard existing.isInbox, !existing.isDeleted else { throw Failure.invalidFolder }
            return existing
        }
        try write(inbox, to: url)
        return inbox
    }

    /// The application provisions Trips when it opens a library. A synchronized
    /// trip or one created through MCP can also provision it independently.
    @discardableResult
    public func ensureTripsFolder() throws -> Folder {
        try withLock { try ensureStoredTripsFolder() }
    }

    private func ensureStoredTripsFolder() throws -> Folder {
        let folder = Folder.trips
        let url = record(folder.id, in: foldersDirectory)
        if try readIfPresent(Folder.self, from: url) != folder {
            try write(folder, to: url)
        }
        return folder
    }

    @discardableResult
    public func ensureMeetingsFolder() throws -> Folder {
        try withLock { try ensureStoredMeetingsFolder() }
    }

    private func ensureStoredMeetingsFolder() throws -> Folder {
        let folder = Folder.meetings
        let url = record(folder.id, in: foldersDirectory)
        if try readIfPresent(Folder.self, from: url) != folder {
            try write(folder, to: url)
        }
        return folder
    }

    private func provisionRootInbox() throws -> [Folder] {
        let rootInbox = try ensureRootInbox()
        var stored = try readAll(Folder.self, in: foldersDirectory)
        // The original sample library wrote its Inbox without a modification date.
        // Keep a user's own same-named or customized folders as ordinary folders.
        let legacy = stored.filter {
            !$0.isDeleted && $0.parentID == nil && !$0.isInbox && $0.modifiedAt == nil && $0.name == "Входящие"
                && $0.icon == "tray" && $0.tint == nil && $0.background == nil && !$0.isPinned
        }
        if !legacy.isEmpty {
            for var folder in legacy {
                let date = Date.now
                try promoteContents(of: folder.id, to: rootInbox.id, at: date, replacementInboxID: rootInbox.id,
                                    preservingFolderPin: true)
                folder.replacementInboxID = rootInbox.id
                folder.deletedAt = date
                try write(folder, to: record(folder.id, in: foldersDirectory))
            }
            try resolvePendingInboxPromotions()
            stored = try readAll(Folder.self, in: foldersDirectory)
        }
        if try retireNestedInboxes(in: stored) { stored = try readAll(Folder.self, in: foldersDirectory) }
        return stored
    }

    /// Rewrite references first and keep the old IDs as local redirects for queued
    /// shares, older backups, and cloud records that arrive out of order.
    @discardableResult
    private func retireNestedInboxes(in folders: [Folder]) throws -> Bool {
        let retired = Dictionary(uniqueKeysWithValues: folders.filter {
            $0.isRetiredInbox && !$0.isDeleted
        }.map { ($0.id, $0) })
        guard !retired.isEmpty else { return false }
        for var note in try readAll(Note.self, in: notesDirectory) {
            guard let id = note.folderID, let inbox = retired[id] else { continue }
            try redirectNote(&note, from: inbox)
            _ = LegacyLibraryMetadata.takeInboxPlacement(from: &note)
            note.revision += 1
            try write(note, to: record(note.id, in: notesDirectory))
        }
        for var folder in folders where !folder.isDeleted && !folder.isRetiredInbox {
            guard let id = folder.parentID, let inbox = retired[id] else { continue }
            folder.parentID = try folderDestination(afterRemoving: inbox)
            folder.sortOrder = nil
            try write(folder, to: record(folder.id, in: foldersDirectory))
        }
        let date = Date.now
        for var inbox in retired.values {
            inbox.deletedAt = date
            try write(inbox, to: record(inbox.id, in: foldersDirectory))
        }
        return true
    }

    @discardableResult
    public func saveAppearance(_ appearance: LibraryAppearance) throws -> LibraryAppearance {
        try withLock {
            let current = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
            return try writeAppearance(appearance, previous: current)
        }
    }

    public func updateAppearance(_ change: (inout LibraryAppearance) -> Void) throws -> LibraryAppearance {
        try withLock {
            let current = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
            var updated = current ?? Self.emptyAppearance
            change(&updated)
            return try writeAppearance(updated, previous: current)
        }
    }

    private func writeAppearance(_ appearance: LibraryAppearance, previous: LibraryAppearance?) throws -> LibraryAppearance {
        var updated = appearance
        let now = Date.now
        updated.darkAppearanceModified = Self.appearanceStyleModified(previous: previous?.darkAppearancePreference,
                                                                    style: updated.darkAppearance, now: now)
        updated.lightAppearanceModified = Self.appearanceStyleModified(previous: previous?.lightAppearancePreference,
                                                                     style: updated.lightAppearance, now: now)
        updated.speechHighlightModified = Self.speechPreference(in: previous)?.modified
        if updated.speechHighlight != previous?.speechHighlight { updated.speechHighlightModified = now }
        let base = previous ?? Self.emptyAppearance
        updated.modified = base.modified
        if try CloudLibraryItem.appearance(updated).version() != CloudLibraryItem.appearance(base).version() {
            updated.modified = now
        }
        try write(updated, to: appearanceURL)
        return updated
    }

    private static var emptyAppearance: LibraryAppearance {
        var appearance = LibraryAppearance()
        appearance.modified = .distantPast
        return appearance
    }

    private static func appearanceStyleModified(previous: AppearanceStylePreference?, style: String?, now: Date) -> Date? {
        guard previous?.style != style else { return previous?.modified }
        guard let previous, previous.modified >= now else { return now }
        return Date(timeIntervalSinceReferenceDate: previous.modified.timeIntervalSinceReferenceDate.nextUp)
    }

    private static func speechPreference(in appearance: LibraryAppearance?) -> SpeechHighlightPreference? {
        guard let appearance else { return nil }
        guard let modified = appearance.speechHighlightModified ?? (appearance.speechHighlight == nil ? nil : appearance.modified) else {
            return nil
        }
        return SpeechHighlightPreference(color: appearance.speechHighlight, modified: modified)
    }

    /// Legacy device preferences are a fallback, never a newer edit than cloud choices.
    @discardableResult
    public func migrateAppearance(_ appearance: LibraryAppearance) throws -> LibraryAppearance {
        try withLock {
            if let current = try readIfPresent(LibraryAppearance.self, from: appearanceURL) { return current }
            var migrated = appearance
            migrated.modified = .distantPast
            try write(migrated, to: appearanceURL)
            return migrated
        }
    }

    @discardableResult
    public func save(_ note: Note, refreshFrontMatterDates: Bool = true, protecting original: Note? = nil) throws -> Note {
        try withLock {
            try saveNote(note, refreshFrontMatterDates: refreshFrontMatterDates, protecting: original)
        }
    }

    /// Capture without an explicit destination uses the current library default.
    @discardableResult
    public func saveNewNote(_ note: Note) throws -> Note {
        try withLock {
            try insertNewNote(note)
        }
    }

    /// A remote deletion can remove the last owner of a file while an edit
    /// is pending. Check and establish ownership under the same disk lock.
    /// Keep the original Markdown even if some local bytes are unavailable.
    public func saveRecoveredDraft(_ note: Note) throws -> (note: Note, missingFiles: Bool) {
        try withLock {
            var copy = note
            let unavailable = CloudLibraryItem.note(copy).attachments.filter {
                !FileManager.default.fileExists(atPath: attachmentURL($0).path(percentEncoded: false))
            }
            if !unavailable.isEmpty {
                copy.attachments.removeAll { unavailable.contains($0) }
                if let image = copy.background?.image, unavailable.contains(image) { copy.background = nil }
            }
            return (try insertNewNote(copy), !unavailable.isEmpty)
        }
    }

    private func insertNewNote(_ note: Note) throws -> Note {
        guard note.revision == 0 else { throw Failure.missing }
        var draft = note
        if note.trip == nil { draft.folderID = try saveFolderID(note.folderID) }
        return try saveNote(draft)
    }

    /// Add the file, transcript, and recovery receipt to the latest saved note.
    @discardableResult
    public func attachVoiceRecording(_ job: VoiceCaptureJob, audio: URL) throws -> (note: Note, previous: Note?) {
        try withLock {
            guard job.attachesToNote == true, let id = job.noteID,
                  var note = try readIfPresent(Note.self, from: record(id, in: notesDirectory)) else {
                throw Failure.missing
            }
            if note.voiceOperationIDs?.contains(job.id) == true { return (note, nil) }
            guard note.allowsVoiceRecording, !note.attachments.contains(where: { $0.id == job.attachment.id }),
                  try audio.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.missing }

            let previous = note
            let destination = attachmentURL(job.attachment)
            let manager = FileManager.default
            let existed = manager.fileExists(atPath: destination.path)
            if existed {
                guard manager.contentsEqual(atPath: audio.path, andPath: destination.path) else { throw Failure.missing }
            } else {
                try installCloudAttachment(audio, at: destination)
            }
            var draft = VoiceDraft(attachmentID: job.attachment.id, language: job.language)
            if !job.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft.transcript = job.transcript
                draft.stage = .transcribed
            }
            note.attachments.append(job.attachment)
            note.voiceRecordings = (note.voiceRecordings ?? []) + [draft]
            note.voiceOperationIDs = (note.voiceOperationIDs ?? []) + [job.id]
            do {
                return (try saveNote(note), previous)
            } catch {
                if !existed { try? removeIfPresent(destination) }
                throw error
            }
        }
    }

    /// Commit a user-initiated meeting and its audio together. The capture ID is
    /// reused on retries, including after a process restart.
    @discardableResult
    public func saveMeetingRecording(id: UUID, title: String, audio: URL, transcript: String?,
                                     language: String, body: String = "") throws -> Note {
        try withLock {
            let noteURL = record(id, in: notesDirectory)
            if let current = try readIfPresent(Note.self, from: noteURL) {
                guard current.voiceOperationIDs?.contains(id) == true else { throw Failure.conflict(current) }
                return current
            }
            guard try readIfPresent(CloudLibraryItem.self, from: record(id, in: deletionsDirectory)) == nil,
                  try audio.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Failure.missing
            }
            _ = try ensureStoredMeetingsFolder()

            var attachment = Attachment(name: "Recording.m4a", type: "public.mpeg-4-audio")
            attachment.id = id
            let destination = attachmentURL(attachment)
            let manager = FileManager.default
            let existed = manager.fileExists(atPath: destination.path)
            if existed {
                guard manager.contentsEqual(atPath: audio.path, andPath: destination.path) else { throw Failure.missing }
            } else {
                try installCloudAttachment(audio, at: destination)
            }

            var note = Note(title: title, body: body, folderID: Folder.meetingsID)
            note.id = id
            var draft = VoiceDraft(attachmentID: attachment.id, language: language)
            draft.isMeeting = true
            if let transcript, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft.transcript = transcript
                draft.stage = .transcribed
            }
            note.attachments = [attachment]
            note.voiceRecordings = [draft]
            note.voiceOperationIDs = [id]
            do {
                return try saveNote(note)
            } catch {
                if !existed { try? removeIfPresent(destination) }
                throw error
            }
        }
    }

    /// Finish transcription only while the audio is still attached and awaiting text.
    public func saveVoiceRecordingTranscript(_ transcript: String, attachmentID: UUID, noteID: UUID) throws -> Note? {
        try withLock {
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  var note = try readIfPresent(Note.self, from: record(noteID, in: notesDirectory)),
                  note.allowsVoiceRecording, note.attachments.contains(where: { $0.id == attachmentID }),
                  let index = note.voiceRecordings?.firstIndex(where: {
                      $0.attachmentID == attachmentID && $0.stage == .recorded
                  }) else { return nil }
            note.voiceRecordings?[index].transcript = transcript
            note.voiceRecordings?[index].stage = .transcribed
            return try saveNote(note, refreshFrontMatterDates: false)
        }
    }

    /// Compare the exact source recording to reject stale processing results while
    /// retaining unrelated edits to the note made during transcription.
    public func saveMeetingAnalysis(_ analysis: MeetingAnalysis, replacing draft: VoiceDraft, noteID: UUID,
                                    preservingEdits: Bool = true) throws -> Note? {
        try withLock {
            guard draft.isMeeting == true || draft.attachmentID == noteID,
                  !(analysis.isLocal && draft.meetingAnalysis?.isLocal == false),
                  analysis.turns.allSatisfy({ $0.start.isFinite && $0.start >= 0 }),
                  var note = try readIfPresent(Note.self, from: record(noteID, in: notesDirectory)),
                  note.allowsVoiceRecording, note.attachments.contains(where: { $0.id == draft.attachmentID }),
                  let index = note.voiceRecordings?.firstIndex(of: draft) else { return nil }
            let transcript = analysis.transcript
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var updated = draft
            updated.isMeeting = true
            updated.transcript = transcript
            updated.stage = .transcribed
            if preservingEdits, let previous = draft.meetingAnalysis {
                updated.meetingAnalysis = analysis.preservingEdits(from: previous)
            } else {
                updated.meetingAnalysis = analysis
            }
            note.voiceRecordings?[index] = updated
            return try saveNote(note, refreshFrontMatterDates: false)
        }
    }

    @discardableResult
    public func createTrip(id: UUID = UUID(), title: String, trip: Trip) throws -> Note {
        try withLock {
            var draft = Note(title: title, trip: trip)
            draft.id = id
            guard draft.hasValidTrip else { throw Failure.invalidTrip }
            if let current = try readIfPresent(Note.self, from: record(id, in: notesDirectory)) {
                guard current.isActive, current.sealed == nil, current.title == title, current.trip == trip else {
                    throw Failure.conflict(current)
                }
                return current
            }
            guard try readIfPresent(CloudLibraryItem.self, from: record(id, in: deletionsDirectory)) == nil else {
                throw Failure.missing
            }
            return try saveNote(draft)
        }
    }

    /// Apply one structured edit to the expected live revision.
    @discardableResult
    public func updateTrip(_ id: UUID, revision: Int, title: String? = nil,
                           _ edit: (inout Trip) throws -> Void) throws -> Note {
        try withLock { try editTrip(id, revision: revision, title: title, edit) }
    }

    /// Install one document before committing its references in the trip.
    /// Multiple reservations can refer to the same document.
    @discardableResult
    public func attachToTrip(_ id: UUID, revision: Int, attachment: Attachment, file: URL,
                             _ edit: (inout Trip) throws -> Void) throws -> Note {
        try attachToTrip(id, revision: revision, attachments: [(attachment, file)], edit)
    }

    /// Install all files referenced by the revised trip, or leave its previous
    /// metadata and files in place if any part of the write fails.
    @discardableResult
    public func attachToTrip(_ id: UUID, revision: Int, attachments: [(Attachment, URL)],
                             _ edit: (inout Trip) throws -> Void) throws -> Note {
        try withLock { try editTrip(id, revision: revision, adding: attachments, edit) }
    }

    private func editTrip(_ id: UUID, revision: Int, title: String? = nil, adding assets: [(Attachment, URL)] = [],
                          shareOperation: UUID? = nil,
                          _ edit: (inout Trip) throws -> Void) throws -> Note {
        let url = record(id, in: notesDirectory)
        guard let current = try readIfPresent(Note.self, from: url), current.isActive,
              current.sealed == nil, let previous = current.trip else { throw Failure.missing }
        guard current.revision == revision else { throw Failure.conflict(current) }
        var trip = previous
        try edit(&trip)
        var updated = current
        updated.trip = trip
        if let title { updated.title = title }
        if let shareOperation { updated.tripShareOperationIDs = (updated.tripShareOperationIDs ?? []) + [shareOperation] }
        let references = trip.referencedAttachmentIDs
        let detached = previous.referencedAttachmentIDs.subtracting(references)
        updated.attachments.removeAll { detached.contains($0.id) }

        let incomingIDs = Set(assets.map { $0.0.id })
        guard incomingIDs.count == assets.count, incomingIDs.isSubset(of: references),
              incomingIDs.isDisjoint(with: Set(current.attachments.map(\.id))) else { throw Failure.invalidTrip }
        updated.attachments.append(contentsOf: assets.map { $0.0 })
        guard updated.hasValidTrip else { throw Failure.invalidTrip }
        guard updated != current else { return current }

        let saved = try installingTripFiles(assets) { try saveNote(updated, refreshFrontMatterDates: false) }
        removeDetachedTripFiles(from: current, ids: detached)
        return saved
    }

    private func installingTripFiles<T>(_ assets: [(Attachment, URL)], save: () throws -> T) throws -> T {
        var newFiles: [URL] = []
        do {
            for (attachment, source) in assets {
                guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw Failure.missing
                }
                let destination = attachmentURL(attachment)
                let manager = FileManager.default
                if manager.fileExists(atPath: destination.path) {
                    // A retry can find a complete copy from an interrupted write.
                    guard manager.contentsEqual(atPath: source.path, andPath: destination.path) else {
                        throw Failure.invalidTrip
                    }
                } else {
                    try installCloudAttachment(source, at: destination)
                    newFiles.append(destination)
                }
            }
            return try save()
        } catch {
            for newFile in newFiles { try? removeIfPresent(newFile) }
            throw error
        }
    }

    func importSharedTrip(_ capture: ShareInbox.TripCapture, from directory: URL) throws -> UUID {
        try withLock {
            let tripID = capture.tripID
            let assets = capture.attachments.map { attachment in
                (attachment, directory.appending(component: attachment.id.uuidString))
            }
            if let current = try readIfPresent(Note.self, from: record(tripID, in: notesDirectory)) {
                // A handoff deletion can fail after the trip was written. The receipt
                // survives edits, moves, and removal of imported content.
                if current.tripShareOperationIDs?.contains(capture.id) == true { return tripID }
                guard case .existing = capture.destination else { throw Failure.conflict(current) }
                _ = try editTrip(tripID, revision: current.revision, adding: assets, shareOperation: capture.id) {
                    try capture.apply(to: &$0)
                }
                return tripID
            }
            guard case .new(let draft) = capture.destination, draft.isValid,
                  try readIfPresent(CloudLibraryItem.self, from: record(tripID, in: deletionsDirectory)) == nil else {
                throw Failure.missing
            }
            var trip = draft.trip
            try capture.apply(to: &trip)
            var note = Note(title: draft.title, trip: trip)
            note.id = tripID
            note.tripShareOperationIDs = [capture.id]
            note.attachments = capture.attachments
            guard Set(note.attachments.map(\.id)).count == assets.count, note.hasValidTrip else { throw Failure.invalidTrip }
            _ = try installingTripFiles(assets) { try saveNote(note) }
            return tripID
        }
    }

    private func removeDetachedTripFiles(from note: Note, ids: Set<UUID>) {
        guard !ids.isEmpty, let notes = try? readAll(Note.self, in: notesDirectory),
              let retained = try? retainedAttachmentFiles(notes) else { return }
        for item in note.attachments where ids.contains(item.id) {
            let path = attachmentURL(item)
            if !retained.contains(path) { try? removeIfPresent(path) }
        }
    }

    private func saveNote(_ note: Note, refreshFrontMatterDates: Bool = true,
                          protecting original: Note? = nil) throws -> Note {
        let url = record(note.id, in: notesDirectory)
        let current = try FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? read(Note.self, from: url) : nil
        if let expiration = current?.expiresAt, expiration <= .now { throw Failure.missing }
        if let current, current.revision != note.revision {
            throw Failure.conflict(current)
        }
        // An editor can save history alone while another client is sealing
        // the same revision. Compare the snapshot inside the write lock.
        if let current, current.sealed == nil, note.sealed != nil,
           original?.versions != current.versions {
            throw Failure.conflict(current)
        }
        if current == nil && note.revision != 0 { throw Failure.missing }
        guard note.hasValidTrip, current?.trip == nil || note.trip != nil else { throw Failure.invalidTrip }
        if note.trip != nil { _ = try ensureStoredTripsFolder() }
        var updated = note
        if let folderID = updated.folderID {
            let folder = try readIfPresent(Folder.self, from: record(folderID, in: foldersDirectory))
            let isRestoring = current?.trashedAt != nil && updated.trashedAt == nil
            if isRestoring, let folder, folder.isDeleted || folder.isRetiredInbox {
                try redirectNote(&updated, from: folder)
            } else if isRestoring, folder == nil {
                updated.folderID = nil
            } else if folder?.isDeleted != false {
                throw Failure.invalidFolder
            }
        }
        if let current {
            updated.preserveMeetingResults(from: current)
            // A history-only write can share our revision. Keep checkpoints made
            // by another open editor even when this edit only changes a tag.
            if current.versions != nil {
                updated.mergeVersions(from: current, includeCurrentBodies: false)
            }
        }
        updated.createdAt = current?.creationDate ?? note.creationDate
        if updated.folderPinID != updated.folderID { updated.folderPinID = nil }
        updated.modified = .now
        updated.updatePinDates(after: current, at: updated.modified)
        if refreshFrontMatterDates, let current {
            updated.refreshFrontMatterDates(after: current, at: updated.modified)
        }
        updated.revision += 1
        if let current, let opened = current.lastOpened, opened > (updated.lastOpened ?? .distantPast) {
            updated.lastOpened = opened
        }
        try write(updated, to: url)
        return updated
    }

    /// History metadata must not change the note's content modification date.
    @discardableResult
    public func saveCheckpoint(_ note: Note) throws -> Note {
        try withLock {
            let url = record(note.id, in: notesDirectory)
            let current = try read(Note.self, from: url)
            guard current.revision == note.revision else { throw Failure.conflict(current) }
            var updated = note
            updated.preserveMeetingResults(from: current)
            updated.mergeVersions(from: current, includeCurrentBodies: false)
            // An envelope is opaque here. A stale writer must reload it. The same
            // applies to a checkpoint that carries an actual content change.
            var content = updated
            content.versions = current.versions
            content.lastOpened = current.lastOpened
            if content != current { updated.revision += 1 }
            updated.modified = current.modified
            updated.createdAt = current.createdAt
            updated.lastOpened = current.lastOpened
            try write(updated, to: url)
            return updated
        }
    }

    /// A restored version is a separate active note. Its source is unchanged.
    @discardableResult
    public func restoreVersion(of id: UUID, versionID: UUID, key: Data? = nil,
                               titleSuffix: String = " — restored") throws -> Note {
        try withLock {
            let stored = try read(Note.self, from: record(id, in: notesDirectory))
            let source: Note
            if stored.sealed != nil {
                guard let key else { throw Vault.Failure.keyUnavailable }
                source = try Vault.open(stored, key: key)
            } else { source = stored }
            guard let version = source.versions?.first(where: { $0.id == versionID }) else { throw Failure.missing }
            let available = stored.sealed == nil ? source.attachments.filter { attachment in
                (try? attachmentURL(attachment).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            } : []
            let restored = NoteAttachmentReference.restoring(in: version.body, available: Set(available.map(\.id)))
            var copy = Note(title: version.title + titleSuffix, body: restored.body, folderID: source.folderID)
            copy.attachments = available.filter { restored.attached.contains($0.id) }
            copy.hiddenFrontMatterDates = version.hiddenFrontMatterDates
            copy.automaticFrontMatterUpdated = version.automaticFrontMatterUpdated
            copy.hasIncompleteFrontMatter = version.hasIncompleteFrontMatter
            copy.tags = source.tags
            if let envelope = stored.sealed, let key {
                let sealed = try Vault.seal(projectingStoredInbox(in: copy), salt: envelope.salt, key: key)
                copy = Vault.lockedRecord(from: copy, envelope: sealed)
            }
            copy.revision = 1
            try write(copy, to: record(copy.id, in: notesDirectory))
            return copy
        }
    }

    public func markOpened(_ id: UUID, at date: Date = .now) throws {
        try withLock {
            let url = record(id, in: notesDirectory)
            var note = try read(Note.self, from: url)
            guard note.isActive else { return }
            note.lastOpened = max(note.lastOpened ?? .distantPast, date)
            try write(note, to: url)
        }
    }

    /// Create an independent active note from the latest saved content. Asset files
    /// are shared safely: cleanup retains files referenced by either note.
    @discardableResult
    public func duplicateNote(_ id: UUID, key: Data? = nil) throws -> Note {
        try withLock {
            let source = try read(Note.self, from: record(id, in: notesDirectory))
            let now = Date.now
            if let expiration = source.expiresAt, expiration <= now { throw Failure.missing }
            var copy: Note
            if source.sealed != nil {
                guard let key else { throw Vault.Failure.keyUnavailable }
                copy = try Vault.open(source, key: key)
            } else {
                copy = source
            }
            copy.id = UUID()
            copy.voiceOperationIDs = nil
            copy.pinned = false
            copy.folderPinID = nil
            copy.pinnedAt = nil
            copy.folderPinnedAt = nil
            copy.createdAt = now
            copy.modified = now
            copy.lastOpened = nil
            copy.revision = 1
            copy.apply(.restoreFromTrash)
            copy.apply(.unarchive)
            if let envelope = source.sealed, let key {
                // Ciphertext authenticates the note UUID, so a protected copy
                // needs a fresh envelope even when its password stays the same.
                let sealed = try Vault.seal(projectingStoredInbox(in: copy), salt: envelope.salt, key: key)
                copy = Vault.lockedRecord(from: copy, envelope: sealed)
            }
            try write(copy, to: record(copy.id, in: notesDirectory))
            return copy
        }
    }

    /// Move metadata only; keep text, protection, attachments and creation dates intact.
    @discardableResult
    public func moveNote(_ id: UUID, to folderID: UUID?, revision: Int, includingProtected: Bool = true) throws -> Note {
        try withLock {
            let url = record(id, in: notesDirectory)
            guard var note = try readIfPresent(Note.self, from: url),
                  includingProtected || note.sealed == nil else { throw Failure.missing }
            guard note.revision == revision else { throw Failure.conflict(note) }
            guard (note.trip != nil) == (folderID == Folder.tripsID) else { throw Failure.systemFolder }
            if let folderID,
               try readIfPresent(Folder.self, from: record(folderID, in: foldersDirectory)).map({ !$0.isDeleted }) != true {
                throw Failure.missing
            }
            guard note.folderID != folderID else { return note }
            note.folderID = folderID
            note.folderPinID = nil
            note.folderPinnedAt = nil
            _ = LegacyLibraryMetadata.takeInboxPlacement(from: &note)
            note.modified = .now
            note.revision += 1
            try write(note, to: url)
            return note
        }
    }

    /// Empty-only deletion is retryable and retained as a synchronized tombstone.
    public func deleteEmptyFolder(_ id: UUID) throws {
        try withLock {
            let url = record(id, in: foldersDirectory)
            guard var folder = try readIfPresent(Folder.self, from: url) else { throw Failure.missing }
            guard !folder.isSystemFolder else { throw Failure.systemFolder }
            if folder.isDeleted {
                try resolvePendingInboxPromotions()
                return
            }
            let inboxID = Folder.inbox(in: id).id
            guard try !readAll(Note.self, in: notesDirectory).contains(where: { $0.folderID == id || $0.folderID == inboxID }),
                  try !readAll(Folder.self, in: foldersDirectory).contains(where: {
                      !$0.isDeleted && (($0.parentID == id && !$0.isInbox) || $0.parentID == inboxID)
                  }) else {
                throw Failure.folderNotEmpty
            }
            let date = Date.now
            try promoteContents(of: id, to: survivingParent(of: id), at: date)
            folder.deletedAt = date
            try write(folder, to: url)
            try resolvePendingInboxPromotions()
        }
    }

    /// Move direct contents before writing the tombstone so deletion can safely be retried.
    public func deleteFolderPreservingContents(_ id: UUID) throws {
        try withLock {
            let url = record(id, in: foldersDirectory)
            guard var folder = try readIfPresent(Folder.self, from: url) else { throw Failure.missing }
            guard !folder.isSystemFolder else { throw Failure.systemFolder }
            let date = folder.deletedAt ?? .now
            try promoteContents(of: id, to: folder.replacementInboxID ?? survivingParent(of: id), at: date,
                                replacementInboxID: folder.replacementInboxID, preservingFolderPin: folder.replacementInboxID != nil)
            if !folder.isDeleted {
                folder.deletedAt = date
                try write(folder, to: url)
            }
            try resolvePendingInboxPromotions()
        }
    }

    @discardableResult
    public func save(_ folder: Folder, preservingParent: Bool = false) throws -> Folder {
        try withLock {
            let url = record(folder.id, in: foldersDirectory)
            var updated = folder
            // An editor may have opened before the last pin, order, or parent change.
            let current = try readIfPresent(Folder.self, from: url)
            guard current?.isDeleted != true, !folder.isDeleted else { throw Failure.missing }
            guard !folder.isSystemFolder, current?.isSystemFolder != true else { throw Failure.systemFolder }
            if preservingParent, let current { updated.parentID = current.parentID }
            if current == nil || current?.parentID != updated.parentID {
                try validateFolderParent(updated.parentID, for: folder.id)
            }
            updated.pinned = current?.pinned
            updated.sortOrder = current?.parentID == updated.parentID ? current?.sortOrder : nil
            updated.modifiedAt = .now
            try write(updated, to: url)
            return updated
        }
    }

    /// Move a subtree by updating its root record. Child folders and notes keep their IDs and locations.
    public func moveFolder(_ id: UUID, to parentID: UUID?) throws -> Folder {
        try withLock {
            let url = record(id, in: foldersDirectory)
            guard var folder = try readIfPresent(Folder.self, from: url), !folder.isDeleted else { throw Failure.missing }
            guard !folder.isSystemFolder else { throw Failure.systemFolder }
            guard folder.parentID != parentID else { return folder }
            try validateFolderParent(parentID, for: id)
            folder.parentID = parentID
            folder.sortOrder = nil
            folder.modifiedAt = .now
            try write(folder, to: url)
            return folder
        }
    }

    private func validateFolderParent(_ parentID: UUID?, for sourceID: UUID) throws {
        var next = parentID
        var seen: Set<UUID> = [sourceID]
        while let id = next {
            guard seen.insert(id).inserted,
                  let parent = try? read(Folder.self, from: record(id, in: foldersDirectory)), !parent.isDeleted else {
                throw Failure.invalidFolder
            }
            if id == parentID, parent.isSystemFolder { throw Failure.systemFolder }
            next = parent.parentID
        }
    }

    public func setFolderPinned(_ pinned: Bool, id: UUID) throws -> Folder {
        try withLock {
            let url = record(id, in: foldersDirectory)
            guard var folder = try readIfPresent(Folder.self, from: url), !folder.isDeleted else { throw Failure.missing }
            guard !folder.isSystemFolder else { throw Failure.systemFolder }
            if folder.isPinned != pinned {
                folder.pinned = pinned ? true : nil
                folder.modifiedAt = .now
                try write(folder, to: url)
            }
            return folder
        }
    }

    /// Reorder siblings without changing the folder tree or any note's location.
    public func moveFolder(_ id: UUID, relativeTo targetID: UUID, after: Bool) throws -> [Folder] {
        try withLock {
            let folders = try readAll(Folder.self, in: foldersDirectory).filter { !$0.isDeleted && !$0.isRetiredInbox }.sorted(by: Folder.orderedBefore)
            guard let source = folders.first(where: { $0.id == id }),
                  let target = folders.first(where: { $0.id == targetID }) else { throw Failure.missing }
            guard !source.isSystemFolder, !target.isSystemFolder else { throw Failure.systemFolder }
            guard source.parentID == target.parentID else { throw Failure.invalidFolder }
            guard id != targetID else { return folders }
            let currentSiblings = folders.filter { !$0.isSystemFolder && $0.parentID == source.parentID }
            var siblings = currentSiblings.filter { $0.id != id }
            guard let targetIndex = siblings.firstIndex(where: { $0.id == targetID }) else { return folders }
            siblings.insert(source, at: targetIndex + (after ? 1 : 0))
            guard siblings.map(\.id) != currentSiblings.map(\.id) else {
                return folders
            }
            var result = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
            for (index, var folder) in siblings.enumerated() {
                if folder.sortOrder != index {
                    folder.sortOrder = index
                    folder.modifiedAt = .now
                    try write(folder, to: record(folder.id, in: foldersDirectory))
                }
                result[folder.id] = folder
            }
            return result.values.sorted(by: Folder.orderedBefore)
        }
    }

    public func attachmentURL(_ attachment: Attachment) -> URL {
        let ext = (attachment.name as NSString).pathExtension
        let base = attachmentsDirectory.appending(component: attachment.id.uuidString)
        return ext.isEmpty ? base : base.appendingPathExtension(ext)
    }

    public func saveAttachment(_ source: URL, as attachment: Attachment) throws {
        try withLock {
            let destination = attachmentURL(attachment)
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    public func saveAttachment(_ data: Data, as attachment: Attachment) throws {
        try withLock { try data.write(to: attachmentURL(attachment), options: .atomic) }
    }

    /// Commit an externally imported note only after every attachment is installed.
    /// Stable IDs make retries safe without overwriting an existing note.
    public func importNote(_ imported: Note, files: [URL], replacingRevision: Int? = nil) throws -> Note {
        try withLock {
            guard imported.sealed == nil, imported.board == nil, imported.trip == nil,
                  imported.folderID != Folder.tripsID,
                  files.count == imported.attachments.count,
                  Set(imported.attachments.map(\.id)).count == files.count else { throw Failure.missing }
            let destination = record(imported.id, in: notesDirectory)
            let current = try readIfPresent(Note.self, from: destination)
            let hiddenDates = imported.hiddenFrontMatterDates ?? current?.hiddenFrontMatterDates
            let sameBody = current?.body.utf8.elementsEqual(imported.body.utf8) == true
            let incompleteFrontMatter = imported.hasIncompleteFrontMatter ?? (sameBody ? current?.hasIncompleteFrontMatter : nil)
            if let current {
                guard current.isActive, current.sealed == nil, current.board == nil, current.trip == nil else {
                    throw Failure.conflict(current)
                }
                let identical = try current.title == imported.title && sameBody &&
                      current.folderID == imported.folderID && current.tags == imported.tags && current.pinned == imported.pinned &&
                      current.creationDate == imported.creationDate && current.modified == imported.modified &&
                      current.hiddenFrontMatterDates == hiddenDates &&
                      current.hasIncompleteFrontMatter == incompleteFrontMatter &&
                      current.attachments == imported.attachments &&
                      (zip(files, current.attachments).allSatisfy { source, attachment in
                          try Data(contentsOf: source) == Data(contentsOf: attachmentURL(attachment))
                      })
                if identical { return current }
                guard replacingRevision == current.revision else { throw Failure.conflict(current) }
            } else if replacingRevision != nil { throw Failure.missing }
            if let folder = imported.folderID,
               try readIfPresent(Folder.self, from: record(folder, in: foldersDirectory)).map({ !$0.isDeleted }) != true { throw Failure.invalidFolder }
            // Validate sources before creating any files.
            for file in files {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.missing }
            }
            var copied: [URL] = []
            do {
                for (source, attachment) in zip(files, imported.attachments) {
                    let target = attachmentURL(attachment)
                    if FileManager.default.fileExists(atPath: target.path) {
                        guard try Data(contentsOf: source) == Data(contentsOf: target) else { throw Failure.missing }
                    } else {
                        try FileManager.default.copyItem(at: source, to: target)
                        copied.append(target)
                    }
                }
                var note = imported
                note.updatePinDates(after: current, at: .now)
                note.hiddenFrontMatterDates = hiddenDates
                note.hasIncompleteFrontMatter = incompleteFrontMatter
                note.revision = (current?.revision ?? 0) + 1
                note.lastOpened = current?.lastOpened
                try write(note, to: destination)
                return note
            } catch {
                for file in copied { try? FileManager.default.removeItem(at: file) }
                throw error
            }
        }
    }

    private struct BackupPlan {
        var inspection: LibraryBackupInspection
        var availableFolders: [UUID: Folder]
        var freshFolders: [Folder]
        var freshNotes: [Note]
        var references: [Attachment]
        var skippedAppearance: Bool
    }

    func inspectBackup(_ backup: LibraryBackupManifest) throws -> LibraryBackupInspection {
        try withLock { try backupPlan(for: backup).inspection }
    }

    // Called under the disk lock for both preview and install. In particular,
    // a folder tombstone is an existing record even though snapshot hides it.
    private func backupPlan(for backup: LibraryBackupManifest) throws -> BackupPlan {
        let folders = Dictionary(uniqueKeysWithValues: try readAll(Folder.self, in: foldersDirectory).map { ($0.id, $0) })
        // Reserve unreadable records by filename. Restore unrelated entries
        // without overwriting bytes that may still be recoverable.
        var notes: [UUID: Note] = [:]
        var damaged = Set<UUID>()
        for url in try recordURLs(in: notesDirectory) {
            do {
                let note = try read(Note.self, from: url)
                guard note.id == UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                      notes.updateValue(note, forKey: note.id) == nil else { throw LibraryBackup.Failure.invalidPackage }
            } catch is DecodingError {
                if let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) { damaged.insert(id) }
            }
        }
        let appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
        let freshFolders = backup.folders.filter { folders[$0.id] == nil }
        let freshNotes = backup.notes.filter { notes[$0.id] == nil && !damaged.contains($0.id) }
        var availableFolders = folders
        for folder in freshFolders { availableFolders[folder.id] = folder }
        var references = freshNotes.flatMap { $0.attachments + ($0.background?.assets ?? []) }
            + freshFolders.flatMap { $0.background?.assets ?? [] }
            + (appearance == nil ? backup.appearance?.assets ?? [] : [])

        // Restore missing bytes only when this local record still references
        // the same file. Never resurrect removed attachments or modify a note.
        var repairs: [URL: Attachment] = [:]
        let assets = Dictionary(uniqueKeysWithValues: backup.assets.map { ($0.id, $0) })
        var checked = Set<URL>()
        func checkExisting(_ asset: Attachment, changedOwner: Bool = false) throws {
            let url = attachmentURL(asset)
            guard checked.insert(url).inserted, FileManager.default.fileExists(atPath: url.path) else { return }
            guard let expected = assets[asset.id] else { throw LibraryBackup.Failure.missingAsset(asset.id) }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            // A newer local owner can legitimately reference newer bytes. No
            // restoration will be attempted for a nonempty local file.
            if changedOwner, values.isRegularFile == true, values.isSymbolicLink != true,
               (values.fileSize ?? 0) > 0 { return }
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  try LibraryBackup.fingerprint(url) == (expected.byteCount, expected.sha256) else {
                throw LibraryBackup.Failure.assetConflict(asset.id)
            }
        }
        for reference in references { try checkExisting(reference) }
        func consider(_ archived: [Attachment], local: [Attachment], changedOwner: Bool) throws {
            let current = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for asset in archived {
                guard let match = current[asset.id], match.type == asset.type else { continue }
                let url = attachmentURL(asset)
                guard url == attachmentURL(match) else { continue }
                try checkExisting(asset, changedOwner: changedOwner)
                if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                    repairs[url] = match
                }
            }
        }
        for note in backup.notes {
            guard let local = notes[note.id] else { continue }
            try consider(note.attachments + (note.background?.assets ?? []),
                     local: local.attachments + (local.background?.assets ?? []), changedOwner: local != note)
        }
        for folder in backup.folders {
            guard let local = folders[folder.id], !local.isDeleted else { continue }
            try consider(folder.background?.assets ?? [], local: local.background?.assets ?? [], changedOwner: local != folder)
        }
        if let appearance { try consider(backup.appearance?.assets ?? [], local: appearance.assets, changedOwner: appearance != backup.appearance) }
        references += repairs.values

        let inspection = LibraryBackupInspection(manifest: backup,
            newFolders: freshFolders.count { !$0.isSystemFolder },
            changedFolders: backup.folders.count { folder in
                !folder.isSystemFolder && (folders[folder.id].map { $0 != folder } ?? false)
            },
            newNotes: freshNotes.count,
            changedNotes: backup.notes.count { note in
                damaged.contains(note.id) || (notes[note.id].map { $0 != note } ?? false)
            },
            sameNotes: backup.notes.count { notes[$0.id] == $0 },
            appearanceWillRestore: appearance == nil && backup.appearance != nil,
            missingAssets: repairs.count)
        return BackupPlan(inspection: inspection, availableFolders: availableFolders, freshFolders: freshFolders,
                          freshNotes: freshNotes, references: references,
                          skippedAppearance: appearance != nil && appearance != backup.appearance)
    }

    /// Merge a validated backup without replacing records changed on this device.
    /// New records retain their original IDs and metadata, so protected notes can
    /// still be opened with their passwords after restoration.
    public func installBackup(_ backup: LibraryBackupManifest, from source: URL) throws -> LibraryBackupResult {
        try withLock {
            let manager = FileManager.default
            let plan = try backupPlan(for: backup)
            let freshFolders = plan.freshFolders
            let freshNotes = plan.freshNotes
            let availableFolders = plan.availableFolders
            let skipped = plan.inspection.changedFolders + plan.inspection.changedNotes + (plan.skippedAppearance ? 1 : 0)
            let assetsByID = Dictionary(uniqueKeysWithValues: backup.assets.map { ($0.id, $0) })
            var targets: [(URL, URL)] = []
            for attachment in plan.references {
                guard assetsByID[attachment.id] != nil else { throw LibraryBackup.Failure.missingAsset(attachment.id) }
                let asset = source.appending(component: "Attachments", directoryHint: .isDirectory)
                    .appending(component: attachment.id.uuidString)
                let target = attachmentURL(attachment)
                if manager.fileExists(atPath: target.path) {
                    guard manager.contentsEqual(atPath: asset.path, andPath: target.path) else {
                        throw LibraryBackup.Failure.assetConflict(attachment.id)
                    }
                } else if !targets.contains(where: { $0.1 == target }) {
                    targets.append((asset, target))
                }
            }
            var created: [URL] = []
            do {
                for (asset, target) in targets {
                    try manager.copyItem(at: asset, to: target)
                    created.append(target)
                }
                for var folder in freshFolders {
                    if folder.isTrips {
                        folder = .trips
                    } else if folder.isMeetings {
                        folder = .meetings
                    } else if folder.parentID == Folder.tripsID {
                        folder.parentID = nil
                        folder.sortOrder = nil
                    } else if folder.isRetiredInbox {
                        folder.deletedAt = .now
                    } else if let parentID = folder.parentID,
                              let removed = availableFolders[parentID], removed.isDeleted || removed.isRetiredInbox || removed.replacementInboxID != nil {
                        folder.parentID = try folderDestination(afterRemoving: removed)
                        folder.sortOrder = nil
                    }
                    let url = record(folder.id, in: foldersDirectory)
                    try write(folder, to: url)
                    created.append(url)
                }
                for var note in freshNotes {
                    let normalized = normalizingTripPlacement(in: note)
                    if normalized.folderID != note.folderID && normalized.trip == nil {
                        _ = try ensureRootInbox()
                    }
                    note = normalized
                    if let id = note.folderID, let removed = availableFolders[id],
                       removed.isDeleted || removed.isRetiredInbox || removed.replacementInboxID != nil {
                        try redirectNote(&note, from: removed)
                    }
                    let url = record(note.id, in: notesDirectory)
                    try write(note, to: url)
                    created.append(url)
                }
                if plan.inspection.appearanceWillRestore, let appearance = backup.appearance {
                    try write(appearance, to: appearanceURL)
                    created.append(appearanceURL)
                }
                return LibraryBackupResult(folders: freshFolders.count { !$0.isSystemFolder }, notes: freshNotes.count,
                                           assets: targets.count, skippedChanges: skipped)
            } catch {
                for url in created.reversed() { try? manager.removeItem(at: url) }
                throw error
            }
        }
    }

    func importShared(_ shared: Note, from directory: URL) throws {
        try withLock {
            let manager = FileManager.default
            let destination = record(shared.id, in: notesDirectory)
            // The app may have stopped after committing the note but before deleting the handoff.
            guard !manager.fileExists(atPath: destination.path(percentEncoded: false)) else { return }
            var note = shared
            note.folderID = try saveFolderID(note.folderID)
            note.revision = 1
            var copied: [URL] = []
            do {
                for attachment in note.attachments {
                    let source = directory.appending(component: attachment.id.uuidString)
                    let target = attachmentURL(attachment)
                    if manager.fileExists(atPath: target.path(percentEncoded: false)) {
                        // Clear an incomplete copy from an interrupted import.
                        try manager.removeItem(at: target)
                    }
                    copied.append(target)
                    try manager.copyItem(at: source, to: target)
                }
                try write(note, to: destination)
            } catch {
                for file in copied { try? manager.removeItem(at: file) }
                throw error
            }
        }
    }

    public func seedIfNeeded(includeSamples: Bool = true) throws {
        try withLock {
            let marker = root.appending(component: ".initialized")
            guard !FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else { return }
            try Data().write(to: marker, options: .atomic)
        }
    }

    public func cloudItems() throws -> [CloudLibraryItem] {
        try withLock {
            let folders = try provisionRootInbox()
            let notes = try purgeExpired(readNormalizedNotes(redirectingThrough: folders), now: .now)
            let deletions = try readAll(CloudLibraryItem.self, in: deletionsDirectory)
            let appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
            return try Self.cloudProjection(notes: notes, folders: folders, deletions: deletions, appearance: appearance)
        }
    }

    /// Build the same wire records for callers that already captured a read-only library snapshot.
    public static func cloudProjection(notes: [Note], folders: [Folder], deletions: [CloudLibraryItem],
                                       appearance: LibraryAppearance?) throws -> [CloudLibraryItem] {
        let noteNames = Set(notes.map { CloudLibraryItem.note($0).recordName })
        var items: [CloudLibraryItem] = []
        if let appearance,
           try CloudLibraryItem.appearance(appearance).version() != CloudLibraryItem.appearance(Self.emptyAppearance).version() {
            items.append(.appearance(appearance))
        }
        if let preference = appearance?.darkAppearancePreference {
            items.append(.darkAppearance(preference))
        }
        if let preference = appearance?.lightAppearancePreference {
            items.append(.lightAppearance(preference))
        }
        if let preference = Self.speechPreference(in: appearance) {
            items.append(.speechHighlight(preference))
        }
        let inboxes = Dictionary(uniqueKeysWithValues: folders.filter(\.isInbox).map { ($0.id, $0) })
        return items + folders.filter { !$0.isInbox }.map(CloudLibraryItem.folder)
            + notes.map { .note(Self.projectingInbox(in: $0, folder: $0.folderID.flatMap { inboxes[$0] })) }
            + deletions.filter { !noteNames.contains($0.recordName) }
    }

    // Project system Inbox notes into their ordinary parent for existing clients.
    // The wire marker restores the logical placement on clients that support Inboxes.
    private static func projectingInbox(in note: Note, folder: Folder?) -> Note {
        guard let folder, folder.isInbox else { return note }
        var wire = note
        _ = LegacyLibraryMetadata.takeInboxPlacement(from: &wire)
        let pinned = note.folderPinID == folder.id
        if !folder.isRetiredInbox { LegacyLibraryMetadata.encodeInboxPlacement(parentID: nil, pinned: pinned, in: &wire) }
        wire.folderID = folder.parentID
        wire.folderPinID = pinned ? folder.parentID : nil
        return wire
    }

    private func cloudVersion(of item: CloudLibraryItem, inbox: Folder? = nil) throws -> String {
        guard case .note(let note) = item else { return try item.version() }
        let projected = if let inbox { Self.projectingInbox(in: note, folder: inbox) }
            else { try projectingStoredInbox(in: note) }
        return try CloudLibraryItem.note(projected).version()
    }

    private func projectingStoredInbox(in note: Note) throws -> Note {
        let folder = try note.folderID.flatMap { try readIfPresent(Folder.self, from: record($0, in: foldersDirectory)) }
        return Self.projectingInbox(in: note, folder: folder)
    }

    private func restoringInbox(in note: Note) throws -> (note: Note, inbox: Folder?) {
        var restored = note
        guard let placement = LegacyLibraryMetadata.takeInboxPlacement(from: &restored) else { return (note, nil) }
        // Nested markers already carry the ordinary destination on the wire,
        // including moves and folder-pin edits made by older clients.
        guard placement.parentID == nil, note.folderID == nil else { return (restored, nil) }
        let inbox = Folder.inbox(in: nil)
        restored.folderID = inbox.id
        restored.folderPinID = placement.pinned ? inbox.id : nil
        return (restored, inbox)
    }

    /// Older clients can omit presentation fields. Preserve known note-level
    /// settings and preserve text-dependent metadata when its source is unchanged.
    /// The caller still remembers the original server version, so preserved
    /// metadata is queued for upload.
    private static func preservingKnownPresentation(_ incoming: CloudLibraryItem,
                                                     from local: CloudLibraryItem?) -> CloudLibraryItem {
        guard case .note(var next) = incoming, case .note(let previous) = local else { return incoming }
        if next.pinned, previous.pinned, next.pinnedAt == nil { next.pinnedAt = previous.pinnedAt }
        if let folderID = next.folderPinID, folderID == previous.folderPinID, next.folderPinnedAt == nil {
            next.folderPinnedAt = previous.folderPinnedAt
        }
        guard next.sealed == nil, previous.sealed == nil else { return .note(next) }
        if let trip = previous.trip, next.trip?.wasDecodedFromLegacyFormat != false {
            // An offline older client may have saved a trip without receiving
            // its newer cloud representation. Keep sections it could not edit.
            let retained = next.trip.map { trip.mergingLegacyProjection($0, allowsRemoval: false) } ?? trip
            next.trip = retained
            next.tripShareOperationIDs = next.tripShareOperationIDs ?? previous.tripShareOperationIDs
            let incomingIDs = Set(next.attachments.map(\.id))
            let tripAssets = retained.referencedAttachmentIDs
            next.attachments += previous.attachments.filter {
                tripAssets.contains($0.id) && !incomingIDs.contains($0.id)
            }
        }
        if next.moveCompletedChecklistItems == nil {
            next.moveCompletedChecklistItems = previous.moveCompletedChecklistItems
        }
        // Older clients keep ordinary attachments but omit their transcripts.
        if let previousRecordings = previous.voiceRecordings {
            let incomingAudio = Set(next.attachments.map(\.id))
            let incomingRecordings = Set((next.voiceRecordings ?? []).map(\.attachmentID))
            let retained = previousRecordings.filter {
                incomingAudio.contains($0.attachmentID) && !incomingRecordings.contains($0.attachmentID)
            }
            if !retained.isEmpty { next.voiceRecordings = (next.voiceRecordings ?? []) + retained }
        }
        if next.hiddenFrontMatterDates == nil {
            next.hiddenFrontMatterDates = previous.hiddenFrontMatterDates
        }
        guard next.body.utf8.elementsEqual(previous.body.utf8) else { return .note(next) }
        if next.automaticFrontMatterUpdated == nil {
            next.automaticFrontMatterUpdated = previous.automaticFrontMatterUpdated
        }
        if next.hasIncompleteFrontMatter == nil {
            next.hasIncompleteFrontMatter = previous.hasIncompleteFrontMatter
        }
        if next.titleInBody == nil, next.title == previous.title {
            next.titleInBody = previous.titleInBody
        }
        for index in next.attachments.indices where next.attachments[index].isInline == nil {
            let attachment = next.attachments[index]
            if let old = previous.attachments.first(where: {
                $0.id == attachment.id && $0.name == attachment.name && $0.type == attachment.type
            }) {
                next.attachments[index].isInline = old.isInline
            }
        }
        return .note(next)
    }

    public func mergeFromCloud(_ source: CloudLibraryItem, previousVersion: String?, files: [URL],
                               previousNoteState: CloudNoteMergeBase? = nil, protectionKey: Data? = nil,
                               sourceRecordVersion: String? = nil, expectedLocalRevision: Int? = nil) throws {
        try withLock {
            var incoming = source.restoringLegacyMetadata
            var incomingInbox: Folder?
            var acceptsFolderTombstone = false
            let local: CloudLibraryItem?
            switch incoming {
            case .folder(var folder):
                if folder.isTrips {
                    _ = try ensureStoredTripsFolder()
                    return
                }
                if folder.isMeetings {
                    _ = try ensureStoredMeetingsFolder()
                    return
                }
                if folder.parentID == Folder.tripsID {
                    folder.parentID = nil
                    folder.sortOrder = nil
                    incoming = .folder(folder)
                }
                local = try readIfPresent(Folder.self, from: record(folder.id, in: foldersDirectory)).map(CloudLibraryItem.folder)
                if case .folder(let previous) = local {
                    if previous.isInbox && !folder.isInbox { return }
                    // A separate ancestor tombstone can reparent this folder
                    // and advance its local date before its own deletion arrives.
                    acceptsFolderTombstone = folder.isDeleted && !previous.isDeleted
                }
                if folder.isInbox {
                    guard folder.id == Folder.inbox(in: folder.parentID).id,
                          !(folder.parentID == nil && folder.isDeleted) else { return }
                }
                if folder.isRetiredInbox {
                    if case .folder(let previous) = local, previous.isDeleted { return }
                    var inbox = folder
                    inbox.deletedAt = nil
                    let others = try readAll(Folder.self, in: foldersDirectory).filter { $0.id != inbox.id }
                    try retireNestedInboxes(in: others + [inbox])
                    return
                }
            case .note(let note):
                local = try cloudNote(note.id)
                if let expectedLocalRevision {
                    guard case .note(let previous) = local else { throw Failure.missing }
                    guard previous.revision == expectedLocalRevision else { throw Failure.conflict(previous) }
                }
                if case .note(let previous) = local, previous.trip != nil, note.sealed != nil { return }
                let placement = try restoringInbox(in: note)
                incoming = .note(placement.note)
                incomingInbox = placement.inbox
            case .deletedNote(let id, _):
                local = try cloudNote(id)
            case .appearance:
                local = try readIfPresent(LibraryAppearance.self, from: appearanceURL).map(CloudLibraryItem.appearance)
            case .darkAppearance:
                let appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
                local = appearance?.darkAppearancePreference.map(CloudLibraryItem.darkAppearance)
            case .lightAppearance:
                let appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
                local = appearance?.lightAppearancePreference.map(CloudLibraryItem.lightAppearance)
            case .speechHighlight:
                let appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL)
                local = Self.speechPreference(in: appearance).map(CloudLibraryItem.speechHighlight)
            }

            incoming = Self.preservingKnownPresentation(incoming, from: local)
            if case .note(let note) = incoming {
                let normalized = normalizingTripPlacement(in: note)
                guard normalized.hasValidTrip else { throw Failure.invalidTrip }
                if normalized.folderID != note.folderID {
                    incomingInbox = normalized.folderID == Folder.inbox(in: nil).id ? Folder.inbox(in: nil) : nil
                    incoming = .note(normalized)
                }
            }
            let sourceVersion = try cloudVersion(of: incoming, inbox: incomingInbox)
            let localVersion = try local.map { try cloudVersion(of: $0) }
            let diverged = localVersion != nil && localVersion != previousVersion && localVersion != sourceVersion
            if case .folder(let previous) = local, previous.isDeleted,
               case .folder(let next) = incoming, !next.isDeleted { return }
            var resolvedNoteConflict = false
            var archivedConflict: Note?
            if diverged, case .note(let next) = incoming, case .note(let previous) = local {
                let base = previousNoteState.flatMap { $0.id == next.id ? $0 : nil }
                let mixedProtection = (next.sealed == nil) != (previous.sealed == nil)
                // The original server digest can differ from the canonical encoding of a legacy note.
                // Keep a newer local edit when the server replays the already acknowledged ancestor.
                if (sourceRecordVersion ?? sourceVersion) == previousVersion { return }
                if mixedProtection, base?.isProtected != true {
                    // Without the user's key the unprotected edit cannot become encrypted history.
                    // The caller keeps the server record and pauses uploads for this note.
                    guard let protectionKey else { throw CloudNoteMergeConflict.protectionChanged }
                    let protected = next.sealed == nil ? previous : next
                    let edit = next.sealed == nil ? next : previous
                    incoming = .note(try protected.resolvingProtectionConflict(with: edit, key: protectionKey))
                    resolvedNoteConflict = true
                } else if let base {
                    let localWins = (previous.modified, localVersion ?? "") > (next.modified, sourceVersion)
                    let preferred = localWins ? previous : next
                    let alternative = localWins ? next : previous
                    if let merged = try preferred.mergingStructuredConflict(from: alternative, base: base) {
                        incoming = .note(merged)
                        resolvedNoteConflict = true
                    }
                } else if previousVersion != nil,
                          (next.board != nil && previous.board != nil && next.board != previous.board
                           || next.trip != nil && previous.trip != nil && next.trip != previous.trip) {
                    // A legacy version-only receipt cannot distinguish a new entry from a deletion.
                    throw CloudNoteMergeConflict.missingStructuredBase
                }
                if resolvedNoteConflict, case .note(let resolved) = incoming {
                    incomingInbox = resolved.folderID == Folder.inbox(in: nil).id ? Folder.inbox(in: nil) : nil
                }
            }
            if !resolvedNoteConflict, case .note(let next) = incoming, case .note(let previous) = local,
               next.sealed == nil, previous.sealed == nil {
                let differentText = !next.title.utf8.elementsEqual(previous.title.utf8)
                    || !next.body.utf8.elementsEqual(previous.body.utf8)
                    || next.hiddenFrontMatterDates != previous.hiddenFrontMatterDates
                    || next.hasIncompleteFrontMatter != previous.hasIncompleteFrontMatter
                let localWins = diverged && (previous.modified, localVersion ?? "") > (next.modified, sourceVersion)
                var merged = localWins ? previous : next
                let other = localWins ? next : previous
                merged.mergeVersions(from: other, includeCurrentBodies: diverged && differentText)
                if diverged, previousVersion != nil, next.trip == nil, previous.trip == nil,
                   next.board == nil, previous.board == nil,
                   Set(next.attachments.map(\.id)) != Set(previous.attachments.map(\.id)) {
                    if let base = previousNoteState, base.id == next.id, !base.isProtected,
                       let ids = base.attachmentIDs {
                        merged.reconcileAttachments(from: other, ancestor: Set(ids))
                    } else if previousNoteState?.isProtected != true, other.trashedAt == nil, merged.trashedAt == nil,
                              !Set(other.attachments.map(\.id)).isSubset(of: merged.attachments.map(\.id)) {
                        let copy = try other.archivedAttachmentConflict()
                        // Never overwrite a recovered copy or recreate a purged one.
                        if try cloudNote(copy.id) == nil { archivedConflict = copy }
                    }
                    // Even when the local text wins, install remote additions
                    // through the normal validated file transfer below.
                    resolvedNoteConflict = true
                    incomingInbox = merged.folderID == Folder.inbox(in: nil).id ? Folder.inbox(in: nil) : nil
                }
                let recordingBase = diverged && previousNoteState?.id == merged.id ? previousNoteState : nil
                try merged.mergeCloudMeetingResults(from: other, base: recordingBase,
                                                    diverged: diverged && previousVersion != nil)
                if localWins && !resolvedNoteConflict {
                    if merged != previous {
                        merged.revision += 1
                        try write(merged, to: record(merged.id, in: notesDirectory))
                    }
                    return
                }
                incoming = .note(merged)
            }
            if !resolvedNoteConflict, case .note(var next) = incoming, case .note(let previous) = local,
               let nextEnvelope = next.sealed, let previousEnvelope = previous.sealed {
                let differentCiphertext = nextEnvelope != previousEnvelope
                let retainBranches = diverged && differentCiphertext
                let localWins = diverged && (previous.modified, localVersion ?? "") > (next.modified, sourceVersion)
                if localWins {
                    var retained = previous
                    retained.mergeEncryptedConflicts(from: next, includeCurrentBranches: retainBranches)
                    if retained.encryptedConflicts != previous.encryptedConflicts {
                        retained.revision += 1
                        try write(retained, to: record(retained.id, in: notesDirectory))
                    }
                    return
                }
                next.mergeEncryptedConflicts(from: previous, includeCurrentBranches: retainBranches)
                incoming = .note(next)
            }
            let incomingVersion = try cloudVersion(of: incoming, inbox: incomingInbox)
            if incoming.usesPresentationZone, let local, let localVersion,
               (local.modified, localVersion) >= (incoming.modified, incomingVersion) {
                return
            }
            if !resolvedNoteConflict, !acceptsFolderTombstone, let local, let localVersion,
               localVersion != previousVersion, localVersion != incomingVersion,
               (local.modified, localVersion) > (incoming.modified, incomingVersion) {
                return
            }

            guard files.count == source.attachments.count else { throw Failure.missing }
            // Reject incomplete downloads before installing any metadata, including folder backgrounds.
            for file in files {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.missing }
            }
            let recoveryAssets = archivedConflict.map { CloudLibraryItem.note($0).attachments } ?? []
            let retainedAssetURLs = Set((incoming.attachments + recoveryAssets).map(attachmentURL))
            for (file, attachment) in zip(files, source.attachments) {
                let destination = attachmentURL(attachment)
                if retainedAssetURLs.contains(destination) {
                    // An unrelated owner may already have the same UUID on this client.
                    if FileManager.default.fileExists(atPath: destination.path),
                       !FileManager.default.contentsEqual(atPath: file.path, andPath: destination.path) {
                        throw LibraryBackup.Failure.assetConflict(attachment.id)
                    }
                    try installCloudAttachment(file, at: destination)
                }
            }
            if var copy = archivedConflict {
                if copy.folderID == Folder.inbox(in: nil).id { _ = try ensureRootInbox() }
                if copy.folderID == Folder.meetingsID { _ = try ensureStoredMeetingsFolder() }
                if let id = copy.folderID,
                   let folder = try readIfPresent(Folder.self, from: record(id, in: foldersDirectory)),
                   folder.isDeleted || folder.isRetiredInbox {
                    try redirectNote(&copy, from: folder)
                }
                try write(copy, to: record(copy.id, in: notesDirectory))
            }
            switch incoming {
            case .folder(var folder):
                if !folder.isDeleted, let parentID = folder.parentID,
                   let parent = try readIfPresent(Folder.self, from: record(parentID, in: foldersDirectory)),
                   parent.isDeleted || parent.isRetiredInbox {
                    folder.parentID = try folderDestination(afterRemoving: parent)
                    folder.sortOrder = nil
                }
                if localVersion != incomingVersion {
                    folder = try breakFolderCycle(installing: folder)
                    try write(folder, to: record(folder.id, in: foldersDirectory))
                }
                if folder.isDeleted { try detachReferences(to: folder.id) }
            case .note(var note):
                if localVersion != incomingVersion {
                    if incomingInbox != nil { _ = try ensureRootInbox() }
                    if note.trip != nil { _ = try ensureStoredTripsFolder() }
                    if note.folderID == Folder.meetingsID { _ = try ensureStoredMeetingsFolder() }
                    note.lastOpened = nil
                    note.revision = 1
                    if case .note(let previous) = local {
                        note.lastOpened = previous.lastOpened
                        note.revision = previous.revision + 1
                    }
                    if let id = note.folderID,
                       let folder = try readIfPresent(Folder.self, from: record(id, in: foldersDirectory)),
                       folder.isDeleted || folder.isRetiredInbox {
                        try redirectNote(&note, from: folder)
                    }
                    try write(note, to: record(note.id, in: notesDirectory))
                    if case .note(let previous) = local, let oldTrip = previous.trip, let trip = note.trip {
                        let detached = oldTrip.referencedAttachmentIDs.subtracting(trip.referencedAttachmentIDs)
                        removeDetachedTripFiles(from: previous, ids: detached)
                    }
                }
                try removeIfPresent(record(note.id, in: deletionsDirectory))
            case .deletedNote(let id, _):
                let notes = try readAll(Note.self, in: notesDirectory)
                try write(incoming, to: record(id, in: deletionsDirectory))
                if let note = notes.first(where: { $0.id == id }) {
                    let retainedFiles = try retainedAttachmentFiles(notes.filter { $0.id != id })
                    try removeNote(note, retainingFiles: retainedFiles)
                }
            case .appearance(var appearance):
                if localVersion != incomingVersion {
                    if case .appearance(let previous) = local {
                        appearance.darkAppearance = previous.darkAppearance
                        appearance.darkAppearanceModified = previous.darkAppearancePreference?.modified
                        appearance.lightAppearance = previous.lightAppearance
                        appearance.lightAppearanceModified = previous.lightAppearancePreference?.modified
                        appearance.speechHighlight = previous.speechHighlight
                        appearance.speechHighlightModified = previous.speechHighlightModified
                    }
                    try write(appearance, to: appearanceURL)
                }
            case .darkAppearance(let preference):
                var appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL) ?? Self.emptyAppearance
                appearance.darkAppearance = preference.style
                appearance.darkAppearanceModified = preference.modified
                try write(appearance, to: appearanceURL)
            case .lightAppearance(let preference):
                var appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL) ?? Self.emptyAppearance
                appearance.lightAppearance = preference.style
                appearance.lightAppearanceModified = preference.modified
                try write(appearance, to: appearanceURL)
            case .speechHighlight(let preference):
                var appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL) ?? Self.emptyAppearance
                appearance.speechHighlight = preference.color
                appearance.speechHighlightModified = preference.modified
                try write(appearance, to: appearanceURL)
            }
        }
    }

    /// Independently valid offline moves can form a cycle once their records meet.
    private func breakFolderCycle(installing incoming: Folder) throws -> Folder {
        var path: [Folder] = []
        var positions: [UUID: Int] = [:]
        var current = incoming
        while !current.isDeleted {
            if let start = positions[current.id] {
                guard var detached = path[start...].min(by: {
                    ($0.modifiedAt ?? .distantPast, $0.id.uuidString) < ($1.modifiedAt ?? .distantPast, $1.id.uuidString)
                }) else { return incoming }
                detached.parentID = nil
                detached.sortOrder = nil
                // Supersede the detached record without overriding later edits to it.
                let previousDate = detached.modifiedAt ?? .distantPast
                detached.modifiedAt = Date(timeIntervalSinceReferenceDate: previousDate.timeIntervalSinceReferenceDate.nextUp)
                if detached.id == incoming.id { return detached }
                // Break the existing link first, so an interrupted merge still leaves an acyclic tree.
                try write(detached, to: record(detached.id, in: foldersDirectory))
                return incoming
            }
            positions[current.id] = path.count
            path.append(current)
            guard let parentID = current.parentID else { break }
            if parentID == incoming.id {
                current = incoming
            } else {
                guard let parent = try readIfPresent(Folder.self, from: record(parentID, in: foldersDirectory)) else { break }
                current = parent
            }
        }
        return incoming
    }

    private func cloudNote(_ id: UUID) throws -> CloudLibraryItem? {
        if let note = try readIfPresent(Note.self, from: record(id, in: notesDirectory)) { return .note(note) }
        return try readIfPresent(CloudLibraryItem.self, from: record(id, in: deletionsDirectory))
    }

    private func detachReferences(to folderID: UUID) throws {
        // A different device may have added/edited an item while the folder was being removed.
        // Preserve them under the surviving parent regardless of delivery order.
        let folder = try read(Folder.self, from: record(folderID, in: foldersDirectory))
        let destination = try folderDestination(afterRemoving: folder)
        let replacement = try folder.replacementInboxID.map { _ in try noteDestination(afterRemoving: folder) } ?? nil
        // A remote folder deletion only repairs local placement. An explicit
        // note update from the same deletion still needs to take precedence.
        try promoteContents(of: folderID, to: destination, at: folder.deletedAt ?? .distantPast,
                            replacementInboxID: replacement, preservingFolderPin: !folder.isInbox && replacement != nil,
                            advancesNoteModificationDate: false)
        try resolvePendingInboxPromotions()
    }

    private func resolvePendingInboxPromotions() throws {
        _ = try readNormalizedNotes()
    }

    private func readNormalizedNotes(redirectingThrough folders: [Folder] = []) throws -> [Note] {
        let removedFolders = Dictionary(folders.filter(\.isDeleted).map { ($0.id, $0) },
                                        uniquingKeysWith: { first, _ in first })
        return try readAll(Note.self, in: notesDirectory).map { note in
            var decoded = note
            CloudNoteCompatibility.restore(&decoded)
            let restored = try restoringInbox(in: decoded)
            var updated = normalizingTripPlacement(in: restored.note)
            if let id = updated.folderID, let removed = removedFolders[id] { try redirectNote(&updated, from: removed) }
            guard updated != note else { return note }
            if restored.inbox != nil || updated.folderID == Folder.inbox(in: nil).id { _ = try ensureRootInbox() }
            if updated.trip != nil { _ = try ensureStoredTripsFolder() }
            updated.revision += 1
            try write(updated, to: record(updated.id, in: notesDirectory))
            return updated
        }
    }

    private func normalizingTripPlacement(in note: Note) -> Note {
        var updated = note
        if note.trip != nil { updated.folderID = Folder.tripsID }
        else if note.folderID == Folder.tripsID { updated.folderID = Folder.inbox(in: nil).id }
        if updated.folderID != note.folderID {
            updated.folderPinID = nil
            updated.folderPinnedAt = nil
        }
        return updated
    }

    private func survivingParent(of folderID: UUID) throws -> UUID? {
        var parent = try readIfPresent(Folder.self, from: record(folderID, in: foldersDirectory))?.parentID
        var seen: Set<UUID> = [folderID]
        while let id = parent {
            guard seen.insert(id).inserted else { return nil }
            guard let folder = try readIfPresent(Folder.self, from: record(id, in: foldersDirectory)),
                  folder.isDeleted else { return id }
            parent = folder.parentID
        }
        return nil
    }

    private func folderDestination(afterRemoving folder: Folder) throws -> UUID? {
        if folder.isRetiredInbox, let parentID = folder.parentID {
            if let parent = try readIfPresent(Folder.self, from: record(parentID, in: foldersDirectory)), parent.isDeleted {
                return try parent.replacementInboxID ?? survivingParent(of: parentID)
            }
            return parentID
        }
        return try folder.replacementInboxID ?? survivingParent(of: folder.id)
    }

    private func noteDestination(afterRemoving folder: Folder) throws -> UUID? {
        if folder.isRetiredInbox { return try folderDestination(afterRemoving: folder) }
        guard var replacement = folder.replacementInboxID else { return try survivingParent(of: folder.id) }
        var visited: Set<UUID> = [folder.id]
        while visited.insert(replacement).inserted {
            guard let next = try readIfPresent(Folder.self, from: record(replacement, in: foldersDirectory)) else { return replacement }
            if next.isRetiredInbox { return try folderDestination(afterRemoving: next) }
            guard next.isDeleted else { return replacement }
            guard let redirect = next.replacementInboxID else { return try survivingParent(of: replacement) }
            replacement = redirect
        }
        return try ensureRootInbox().id
    }

    private func redirectNote(_ note: inout Note, from folder: Folder) throws {
        note.folderID = try noteDestination(afterRemoving: folder)
        note.folderPinID = (folder.isRetiredInbox || folder.replacementInboxID != nil) && note.folderPinID == folder.id
            ? note.folderID : nil
        if note.folderPinID == nil { note.folderPinnedAt = nil }
    }

    private func promoteContents(of folderID: UUID, to parentID: UUID?, at date: Date,
                                 replacementInboxID: UUID? = nil, preservingFolderPin: Bool = false,
                                 advancesNoteModificationDate: Bool = true) throws {
        let noteDestination = replacementInboxID ?? parentID
        for var note in try readAll(Note.self, in: notesDirectory) where note.folderID == folderID {
            note.folderID = noteDestination
            note.folderPinID = preservingFolderPin && note.folderPinID == folderID ? noteDestination : nil
            if note.folderPinID == nil { note.folderPinnedAt = nil }
            if advancesNoteModificationDate && !preservingFolderPin { note.modified = max(note.modified, date) }
            note.revision += 1
            try write(note, to: record(note.id, in: notesDirectory))
        }
        for var child in try readAll(Folder.self, in: foldersDirectory) where !child.isDeleted && child.parentID == folderID {
            if child.isInbox {
                try promoteContents(of: child.id, to: parentID, at: date, replacementInboxID: replacementInboxID,
                                    advancesNoteModificationDate: advancesNoteModificationDate)
                child.replacementInboxID = nil
                child.deletedAt = date
            } else {
                child.parentID = parentID
                child.sortOrder = nil
                child.modifiedAt = max(child.modifiedAt ?? .distantPast, date)
            }
            try write(child, to: record(child.id, in: foldersDirectory))
        }
    }

    private func installCloudAttachment(_ source: URL, at destination: URL) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path(percentEncoded: false)) else { return }
        let staged = attachmentsDirectory.appending(component: ".\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staged) }
        try manager.copyItem(at: source, to: staged)
        try manager.moveItem(at: staged, to: destination)
    }

    private func purgeExpired(_ notes: [Note], now: Date) throws -> [Note] {
        let expired = notes.filter { $0.expiresAt.map { $0 <= now } == true }
        guard !expired.isEmpty else { return notes }

        let expiredIDs = Set(expired.map(\.id))
        let retained = notes.filter { !expiredIDs.contains($0.id) }
        let retainedFiles = try retainedAttachmentFiles(retained)
        for note in expired {
            let deletion = CloudLibraryItem.deletedNote(id: note.id, modified: max(note.modified, note.expiresAt ?? now))
            try write(deletion, to: record(note.id, in: deletionsDirectory))
            try removeNote(note, retainingFiles: retainedFiles)
        }
        return retained
    }

    private func removeNote(_ note: Note, retainingFiles retainedFiles: Set<URL>) throws {
        for file in CloudLibraryItem.note(note).attachments.map(attachmentURL) where !retainedFiles.contains(file) {
            try removeIfPresent(file)
        }
        try removeIfPresent(record(note.id, in: notesDirectory))
    }

    private func retainedAttachmentFiles(_ notes: [Note]) throws -> Set<URL> {
        let folders = try readAll(Folder.self, in: foldersDirectory).flatMap { $0.background?.assets ?? [] }
        let appearance = try readIfPresent(LibraryAppearance.self, from: appearanceURL)?.assets ?? []
        return Set((notes.flatMap { CloudLibraryItem.note($0).attachments } + folders + appearance).map(attachmentURL))
    }

    private func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch CocoaError.fileNoSuchFile {}
    }

    private func withLock<T>(_ action: () throws -> T) throws -> T {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(root.appending(component: ".lock").path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw Failure.lockUnavailable }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw Failure.lockUnavailable }
        }
        defer { flock(descriptor, LOCK_UN) }
        for directory in [notesDirectory, foldersDirectory, attachmentsDirectory, deletionsDirectory] {
            if !manager.fileExists(atPath: directory.path(percentEncoded: false)) {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
        }
        return try action()
    }

    private func record(_ id: UUID, in directory: URL) -> URL {
        directory.appending(component: id.uuidString).appendingPathExtension("json")
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private func read(_ type: Note.Type, from url: URL) throws -> Note {
        var note = try JSONDecoder().decode(type, from: Data(contentsOf: url))
        CloudNoteCompatibility.restore(&note)
        return note
    }

    private func readIfPresent(_ type: Note.Type, from url: URL) throws -> Note? {
        do { return try read(type, from: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func readIfPresent<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        do { return try read(type, from: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func readAll<T: Decodable>(_ type: T.Type, in directory: URL) throws -> [T] {
        try recordURLs(in: directory).map { try read(type, from: $0) }
    }

    private func recordURLs(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "json" }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
