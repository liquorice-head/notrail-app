import CryptoKit
import Foundation

public enum CloudLibraryItem: Codable, Sendable {
    case folder(Folder)
    case note(Note)
    case deletedNote(id: UUID, modified: Date)
    case appearance(LibraryAppearance)
    case darkAppearance(AppearanceStylePreference)
    case lightAppearance(AppearanceStylePreference)
    case speechHighlight(SpeechHighlightPreference)

    public static let darkAppearanceRecordName = "dark-appearance"
    public static let lightAppearanceRecordName = "light-appearance"
    public static let speechHighlightRecordName = "speech-highlight"

    public var usesPresentationZone: Bool {
        Self.isPresentationRecord(named: recordName)
    }

    public static func isPresentationRecord(named name: String) -> Bool {
        name == darkAppearanceRecordName || name == lightAppearanceRecordName || name == speechHighlightRecordName
    }

    public var recordName: String {
        switch self {
        case .folder(let folder): "folder-\(folder.id.uuidString)"
        case .note(let note): "note-\(note.id.uuidString)"
        case .deletedNote(let id, _): "note-\(id.uuidString)"
        case .appearance: "appearance"
        case .darkAppearance: Self.darkAppearanceRecordName
        case .lightAppearance: Self.lightAppearanceRecordName
        case .speechHighlight: Self.speechHighlightRecordName
        }
    }

    public var modified: Date {
        switch self {
        case .folder(let folder): folder.deletedAt ?? folder.modifiedAt ?? .distantPast
        case .note(let note): note.modified
        case .deletedNote(_, let modified): modified
        case .appearance(let appearance): appearance.modified
        case .darkAppearance(let preference), .lightAppearance(let preference): preference.modified
        case .speechHighlight(let preference): preference.modified
        }
    }

    public var attachments: [Attachment] {
        switch self {
        case .note(let note): note.attachments + (note.background?.assets ?? [])
        case .folder(let folder): folder.background?.assets ?? []
        case .appearance(let appearance): appearance.assets
        case .deletedNote, .darkAppearance, .lightAppearance, .speechHighlight: []
        }
    }

    public func payload() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        switch self {
        case .note(var note):
            // Opening a note and receiving a new local revision do not change its cloud version.
            note.lastOpened = nil
            note.revision = 0
            try CloudNoteCompatibility.project(&note)
            encoder.userInfo[CloudNoteCompatibility.projectTrip] = true
            LegacyLibraryMetadata.encodeChecklistSorting(in: &note)
            return try encoder.encode(Self.note(note))
        case .folder(var folder):
            LegacyLibraryMetadata.encodeFolderRedirect(in: &folder)
            folder.systemInbox = nil
            return try encoder.encode(Self.folder(folder))
        case .appearance(var appearance):
            appearance.darkAppearance = nil
            appearance.darkAppearanceModified = nil
            appearance.lightAppearance = nil
            appearance.lightAppearanceModified = nil
            appearance.speechHighlight = nil
            appearance.speechHighlightModified = nil
            return try encoder.encode(Self.appearance(appearance))
        case .deletedNote, .darkAppearance, .lightAppearance, .speechHighlight:
            return try encoder.encode(self)
        }
    }

    var restoringLegacyMetadata: Self {
        switch self {
        case .note(var note):
            LegacyLibraryMetadata.restoreChecklistSorting(in: &note)
            CloudNoteCompatibility.restore(&note)
            return .note(note)
        case .folder(var folder):
            LegacyLibraryMetadata.restoreFolderRedirect(in: &folder)
            if folder.id == Folder.inbox(in: folder.parentID).id { folder.systemInbox = true }
            return .folder(folder)
        default:
            return self
        }
    }

    public func version() throws -> String { Self.version(of: try payload()) }

    public static func version(of payload: Data) -> String {
        Data(SHA256.hash(data: payload)).base64EncodedString()
    }
}
