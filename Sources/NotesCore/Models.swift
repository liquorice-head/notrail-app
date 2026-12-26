import CryptoKit
import Foundation

public struct Folder: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var voiceOperationIDs: [UUID]?
    public var parentID: UUID?
    public var name: String
    public var icon: String
    public var tint: String?
    public var background: LibraryBackground?
    public internal(set) var modifiedAt: Date?
    // Older folder records have no pin field.
    var pinned: Bool?
    // Absent in older libraries; those folders retain alphabetical order.
    var sortOrder: Int?
    // Keep a cloud tombstone so an offline client cannot resurrect a removed folder.
    var deletedAt: Date?
    var systemInbox: Bool?
    var replacementInboxID: UUID?

    public var isPinned: Bool { pinned == true }
    public var isDeleted: Bool { deletedAt != nil }
    public var isInbox: Bool { systemInbox == true }
    public static let tripsID = UUID(uuidString: "A6E4AB95-BA82-46F4-9CF5-D40261FBA4C4")!
    public var isTrips: Bool { id == Self.tripsID }
    public static let meetingsID = UUID(uuidString: "F6CC6532-35B2-4287-A741-228B5C2D686A")!
    public var isMeetings: Bool { id == Self.meetingsID }
    public var isSystemFolder: Bool { isInbox || isTrips || isMeetings }
    var isRetiredInbox: Bool { isInbox && parentID != nil }

    public static func orderedBefore(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.isInbox != rhs.isInbox { return lhs.isInbox }
        if lhs.isTrips != rhs.isTrips { return lhs.isTrips }
        if lhs.isMeetings != rhs.isMeetings { return lhs.isMeetings }
        if lhs.sortOrder != rhs.sortOrder {
            return (lhs.sortOrder ?? .max) < (rhs.sortOrder ?? .max)
        }
        let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    public init(name: String, parentID: UUID? = nil, icon: String = "folder", tint: String? = nil) {
        self.name = name
        self.parentID = parentID
        self.icon = icon
        self.tint = tint
    }

    static var trips: Self {
        var folder = Self(name: "Trips", icon: "suitcase.rolling")
        folder.id = tripsID
        return folder
    }

    static var meetings: Self {
        var folder = Self(name: "Meetings", icon: "waveform")
        folder.id = meetingsID
        return folder
    }

    static func inbox(in parentID: UUID?) -> Self {
        let identity = "notrail.system-inbox." + (parentID?.uuidString ?? "root")
        var bytes = Array(SHA256.hash(data: Data(identity.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        var folder = Self(name: "Inbox", parentID: parentID, icon: "tray")
        folder.id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        folder.systemInbox = true
        return folder
    }
}

public struct Attachment: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var type: String
    public var recognizedText: String?
    public var markup: NoteDrawing?
    /// Inline assets remain available for Undo after their Markdown anchor is removed.
    /// Older attachments without this field keep their below-text presentation.
    public var isInline: Bool?

    public init(name: String, type: String) {
        self.name = name
        self.type = type
    }
}

public struct Board: Codable, Equatable, Sendable {
    public struct Lane: Codable, Identifiable, Equatable, Sendable {
        public var id = UUID()
        public var name: String
        public init(_ name: String) { self.name = name }
    }

    public enum Priority: String, Codable, CaseIterable, Identifiable, Sendable {
        case low, normal, high
        public var id: Self { self }
        public var title: String {
            switch self {
            case .low: "Low"
            case .normal: "Regular"
            case .high: "High"
            }
        }
    }

    public struct Card: Codable, Identifiable, Equatable, Sendable {
        public var id = UUID()
        public var title: String
        public var details: String
        public var laneID: UUID
        public var priority: Priority

        public init(title: String = "", details: String = "", laneID: UUID, priority: Priority = .normal) {
            self.title = title
            self.details = details
            self.laneID = laneID
            self.priority = priority
        }
    }

    public var lanes = [Lane("Backlog"), Lane("In Progress"), Lane("Done")]
    public var cards: [Card] = []
    public init() {}
}

public struct VoiceDraft: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable { case recorded, transcribed, formatted }
    public var attachmentID: UUID
    public var language: String
    public var stage: Stage = .recorded
    public var transcript: String?
    /// Preserved when a meeting is moved or duplicated. Older recordings had no origin flag.
    public var isMeeting: Bool?
    public var meetingAnalysis: MeetingAnalysis?

    public init(attachmentID: UUID, language: String) {
        self.attachmentID = attachmentID
        self.language = language
    }
}

public struct Note: Codable, Identifiable, Equatable, Sendable {
    public enum LifecycleAction: Sendable { case archive, trash, unarchive, restoreFromTrash }

    public var id = UUID()
    public var voiceOperationIDs: [UUID]?
    public var folderID: UUID?
    public var title: String
    public var body: String
    /// The last automatic YAML value. A manually changed value takes ownership
    /// of the key, and imported notes have no automatic value.
    public var automaticFrontMatterUpdated: String?
    /// Dates omitted from the note's visible Front Matter. System timestamps
    /// remain available for sorting and history.
    public var hiddenFrontMatterDates: [FrontMatterDateField]?
    /// Distinguishes a partially edited YAML envelope from ordinary Markdown
    /// with leading thematic breaks.
    public var hasIncompleteFrontMatter: Bool?
    /// Text checkpoints captured when the editor closes. Kept inside the
    /// encrypted payload for protected notes.
    public var versions: [NoteVersion]?
    /// Ciphertext for divergent offline edits of a protected note.
    public var encryptedConflicts: [NoteEncryptedConflict]?
    /// Imported rich documents keep their first paragraph (including title styles)
    /// in the body, instead of displaying a second independent title field.
    public var titleInBody: Bool?
    /// Older notes can inherit the device's previous checklist setting.
    public var moveCompletedChecklistItems: Bool?
    public var tags: [String] = []
    public var attachments: [Attachment] = []
    public var background: LibraryBackground?
    public var drawings: [NoteDrawing]?
    public var board: Board?
    public var trip: Trip?
    /// Receipts for durable share-extension deliveries, including removed bookmarks.
    var tripShareOperationIDs: [UUID]?
    public var voice: VoiceDraft?
    public var voiceRecordings: [VoiceDraft]?
    public var sealed: Vault.Envelope?
    public var pinned = false
    public var folderPinID: UUID?
    public internal(set) var pinnedAt: Date?
    public internal(set) var folderPinnedAt: Date?
    public var modified = Date()
    public internal(set) var createdAt: Date?
    public var lastOpened: Date?
    public private(set) var archivedAt: Date?
    public private(set) var trashedAt: Date?
    public var revision = 0

    public var allowsVoiceRecording: Bool { isActive && sealed == nil && board == nil && trip == nil }

    public init(title: String = "", body: String = "", folderID: UUID? = nil, board: Board? = nil, trip: Trip? = nil) {
        self.title = title
        self.body = body
        self.folderID = trip == nil ? folderID : Folder.tripsID
        self.board = board
        self.trip = trip
        self.moveCompletedChecklistItems = true
        self.createdAt = modified
    }

    public init(importingMarkdown source: String, fallbackTitle: String, folderID: UUID? = nil) {
        let frontMatter = MarkdownFrontMatter.parse(source)
        let prose = frontMatter?.body ?? source
        let start = frontMatter == nil ? prose.startIndex : Self.firstMarkdownContentIndex(in: prose)
        let lines = prose[start...].split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let heading = lines.first, heading.hasPrefix("# ") else {
            self.init(title: fallbackTitle, body: source, folderID: folderID)
            return
        }

        let remainder = lines.dropFirst().first ?? ""
        let body: String
        if let frontMatter {
            // Preserve the lines before the heading and the source after its separator.
            let afterHeading = remainder.first?.isNewline == true ? remainder.dropFirst() : remainder
            body = frontMatter.prefix + String(prose[..<start]) + String(afterHeading)
        } else {
            body = remainder.trimmingCharacters(in: .newlines)
        }
        let formatted = MarkdownParagraphLayout.split(String(heading))
        // Keep the H1 in place if extracting it would discard its style or
        // turn a pair of Markdown rules in the prose into a YAML prefix.
        let keepHeading = formatted.layout != nil || (frontMatter == nil && MarkdownFrontMatter.parse(body) != nil)
        self.init(title: String(formatted.text.dropFirst(2)), body: keepHeading ? source : body, folderID: folderID)
        if keepHeading { titleInBody = true }
    }

    public func markdownForExport(title: String, includingDefaultFrontMatter: Bool = false) -> String {
        let body = includingDefaultFrontMatter ? frontMatterProjection.source : body
        if titleInBody == true { return body }
        guard let frontMatter = MarkdownFrontMatter.parse(body) else { return "# \(title)\n\n\(body)" }
        let prose = frontMatter.body
        let start = Self.firstMarkdownContentIndex(in: prose)
        let lineEnding = frontMatter.prefix.last.flatMap { $0.isNewline ? $0 : nil }
            ?? frontMatter.prefix.first(where: \.isNewline) ?? "\n"
        let lineBreak = String(lineEnding)
        let heading = "# \(title)\(lineBreak)\(lineBreak)"
        return frontMatter.replacingBody(with: String(prose[..<start]) + heading + String(prose[start...]))
    }

    private static func firstMarkdownContentIndex(in prose: String) -> String.Index {
        let whitespace = prose.prefix(while: \.isWhitespace)
        return whitespace.lastIndex(where: \.isNewline).map { prose.index(after: $0) } ?? prose.startIndex
    }

    /// Keep source timestamps when importing a document from another notes app.
    public mutating func setImportedDates(created: Date, modified: Date) {
        createdAt = created
        self.modified = modified
    }

    public var creationDate: Date { createdAt ?? modified }

    public static func orderedByPinDate(_ notes: [Note], inFolder: Bool) -> [Note] {
        notes.sorted { lhs, rhs in
            // Older records only stored the pin flag. Their creation dates
            // provide a stable fallback independent of later activity.
            let left = (inFolder ? lhs.folderPinnedAt : lhs.pinnedAt) ?? lhs.creationDate
            let right = (inFolder ? rhs.folderPinnedAt : rhs.pinnedAt) ?? rhs.creationDate
            if left != right { return left > right }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    mutating func updatePinDates(after previous: Note?, at date: Date) {
        pinnedAt = pinned ? (previous?.pinned == true ? previous?.pinnedAt : date) : nil
        folderPinnedAt = folderPinID.map { id in
            previous?.folderPinID == id ? previous?.folderPinnedAt : date
        } ?? nil
    }

    public var displayTitle: String {
        displayTitle(untitled: "Untitled", locked: "Locked Note")
    }

    public func displayTitle(untitled: @autoclosure () -> String, locked: @autoclosure () -> String) -> String {
        if sealed != nil { return locked() }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let prose = MarkdownFrontMatter.body(in: body)
        if let first = prose.split(whereSeparator: \.isNewline).first(where: { $0.trimmingCharacters(in: .whitespaces) != "***" }) {
            let headline = MarkdownBlock.removingEditorMetadata(fromSummaryLine: String(first))
                .trimmingCharacters(in: CharacterSet(charactersIn: "#>*- "))
            if !headline.isEmpty { return String(MarkdownPlainText.inline(headline).prefix(80)) }
        }
        return untitled()
    }

    public var preview: String {
        preview(locked: "Open to unlock", voiceDraft: "Voice Draft")
    }

    public func preview(locked: @autoclosure () -> String, voiceDraft: @autoclosure () -> String) -> String {
        if sealed != nil { return locked() }
        if let board { return "Kanban · \(board.cards.count)" }
        if let trip { return trip.destination }
        if voice?.stage == .recorded { return voiceDraft() }
        let prose = MarkdownFrontMatter.body(in: body)
        let lines = prose.split(whereSeparator: \.isNewline).filter { $0.trimmingCharacters(in: .whitespaces) != "***" }
        let previewLine = titleInBody == true || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? lines.dropFirst().first : lines.first
        return previewLine.map {
            String(MarkdownPlainText.inline(MarkdownBlock.removingEditorMetadata(fromSummaryLine: String($0))).prefix(170))
                .trimmingCharacters(in: CharacterSet(charactersIn: "#>*- "))
        } ?? ""
    }

    public var isActive: Bool { archivedAt == nil && trashedAt == nil }
    public var expiresAt: Date? { trashedAt?.addingTimeInterval(30 * 24 * 60 * 60) }

    public mutating func apply(_ action: LifecycleAction, at date: Date = .now) {
        switch action {
        case .archive where isActive: archivedAt = date
        case .trash where trashedAt == nil: trashedAt = date
        case .unarchive where trashedAt == nil: archivedAt = nil
        case .restoreFromTrash: trashedAt = nil
        default: break
        }
    }

    mutating func copyLifecycle(from note: Note) {
        archivedAt = note.archivedAt
        trashedAt = note.trashedAt
    }

    public func matches(_ query: String) -> Bool {
        guard isActive, sealed == nil else { return false }
        guard !query.allSatisfy(\.isWhitespace) else { return true }
        return NoteSearchDocument(note: self).matches(query)
    }
}

public struct LibrarySnapshot: Equatable, Sendable {
    public var appearance: LibraryAppearance?
    public var defaultSaveFolderID: UUID?
    public var folders: [Folder] = []
    public var notes: [Note] = []
    public internal(set) var damagedRecordPaths: Set<String> = []
    public var activeNotes: [Note] { notes.filter(\.isActive) }

    public func hasDamagedNoteRecord(_ id: UUID) -> Bool {
        damagedRecordPaths.contains("Notes/\(id.uuidString).json")
    }

    public init() {}
}
